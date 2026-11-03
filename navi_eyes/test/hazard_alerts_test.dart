import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/services/hazard/hazard_alerts.dart';
import 'package:navi_eyes/services/hazard/hazard_scorer.dart';
import 'package:navi_eyes/services/mobility/mobility_perception.dart';
import 'package:navi_eyes/services/mobility/object_proximity.dart';
import 'package:navi_eyes/services/mobility/object_tracker.dart';
import 'package:navi_eyes/services/mobility/walking_corridor.dart';
import 'package:navi_eyes/services/voice/voice_commands.dart';

import 'support/mobility_fixtures.dart';

const _noTrend = TrendEstimate.none(TrendReason.insufficientSamples, 0);
const _approaching = TrendEstimate(
  direction: TrendDirection.approachingEstimate,
  reason: TrendReason.estimated,
  sampleCount: 4,
  ratePerSecond: 0.5,
);

ObjectProximity _proximity(Rect box, double value) =>
    const ObjectProximityEstimator().estimate(
      box,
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

MobilityObject _object({
  String label = 'person',
  int trackId = 1,
  Rect box = const Rect.fromLTRB(0.4, 0.5, 0.6, 0.95),
  double proximity = 0.9,
  bool inPath = true,
  bool confirmed = true,
  TrendEstimate trend = _noTrend,
}) => MobilityObject(
  track: TrackedObject(
    trackId: trackId,
    object: detected(label, box),
    confirmed: confirmed,
    hits: confirmed ? 3 : 1,
    firstSeen: epoch,
    areaTrend: trend,
    proximityTrend: _noTrend,
  ),
  proximity: _proximity(box, proximity),
  corridor: CorridorOverlap(
    boxFraction: inPath ? 1 : 0,
    corridorFraction: 0.2,
    contactInCorridor: inPath,
  ),
);

/// Corredor sintético: las fracciones dadas van en la banda [band] (0 = la
/// más cercana) y el resto es suelo.
CorridorSemantics _corridor({
  double stairs = 0,
  double pole = 0,
  double road = 0,
  int band = 0,
  DateTime? observedAt,
}) => CorridorSemantics(
  status: CorridorSemanticsStatus.valid,
  observedAt: observedAt ?? epoch,
  bands: [
    for (var i = 0; i < 3; i++)
      CorridorBand(
        index: i,
        top: 0.85 - i * 0.15,
        bottom: 1 - i * 0.15,
        cellCount: 100,
        classFractions: i == band
            ? {
                'floor': 1 - stairs - pole - road,
                'stairs': stairs,
                'pole': pole,
                'road': road,
              }
            : {'floor': 1},
        unlabeledFraction: 0,
      ),
  ],
);

const _noCorridor = CorridorSemantics.invalid(
  CorridorSemanticsStatus.unavailable,
);

HazardAlert? _evaluate(
  HazardAlertManager manager,
  List<MobilityObject> objects,
  int milliseconds, {
  CorridorSemantics corridor = _noCorridor,
  bool trafficLightInView = false,
}) {
  final snapshot = MobilitySnapshot(
    generation: 1,
    timestamp: at(milliseconds),
    objects: objects,
    corridor: corridor,
  );
  return manager.evaluate(
    snapshot: snapshot,
    assessments: const HazardScorer().assessSnapshot(snapshot),
    now: at(milliseconds),
    trafficLightInView: trafficLightInView,
  );
}

void main() {
  test('persona confirmada, cerca y en el camino: aviso hablado', () {
    final alert = _evaluate(HazardAlertManager(), [_object()], 0);
    expect(alert, isNotNull);
    expect(alert!.kind, HazardAlertKind.object);
    expect(alert.trackId, 1);
    expect(alert.message, 'Cuidado, persona al frente, muy cerca.');
  });

  test('las frases precargadas son las mismas que se dicen', () {
    final phrases = commonAlertPhrases();
    final car = _object(
      label: 'car',
      box: const Rect.fromLTRB(0.05, 0.5, 0.3, 0.95),
      trend: _approaching,
    );
    for (final message in [
      objectAlertMessage(_object()),
      objectAlertMessage(_object(proximity: 0.6)),
      objectAlertMessage(_object(trend: _approaching)),
      objectAlertMessage(_object(label: 'dog')),
      objectAlertMessage(car),
      approachingAlertMessage(car),
      approachingAlertMessage(_object(label: 'motorcycle')),
    ]) {
      expect(phrases, contains(message));
    }
    expect(phrases.toSet(), hasLength(phrases.length));
  });

  test('la frase dice el lado y la cercanía; sin metros', () {
    final left = _object(
      label: 'car',
      box: const Rect.fromLTRB(0.05, 0.5, 0.3, 0.95),
      proximity: 0.6,
    );
    expect(
      objectAlertMessage(left),
      'Cuidado, automóvil a tu izquierda, cerca.',
    );
    expect(
      objectAlertMessage(_object(trend: _approaching)),
      'Cuidado, persona acercándose al frente.',
    );
    expect(objectAlertMessage(_object()), isNot(contains('metro')));
  });

  test('fuera del camino, no confirmado u objeto pequeño: silencio; una '
      'persona lejos en el camino: solo que está ahí', () {
    final manager = HazardAlertManager();
    expect(_evaluate(manager, [_object(inPath: false)], 0), isNull);
    expect(_evaluate(manager, [_object(confirmed: false)], 0), isNull);
    expect(_evaluate(manager, [_object(label: 'cup')], 0), isNull);
    expect(_evaluate(manager, const [], 0), isNull);
    // Lejos en el camino: se avisa que está, sin decir que está cerca.
    final far = _evaluate(HazardAlertManager(), [_object(proximity: 0.2)], 0)!;
    expect(far.level, HazardAlertLevel.high);
    expect(far.message, 'Atención, persona al frente.');
  });

  test('profundidad ausente nunca produce un aviso de peligro', () {
    MobilityObject withoutDepth(String label) => MobilityObject(
      track: _object(label: label).track,
      proximity: const ObjectProximity.invalid(ProximityStatus.stale),
      corridor: _object().corridor,
    );
    // Una persona o un carro sin distancia: solo que está ahí (P1), nunca
    // «cerca» ni un aviso de peligro.
    for (final label in ['person', 'car']) {
      final alert = _evaluate(HazardAlertManager(), [withoutDepth(label)], 0);
      expect(alert?.level, HazardAlertLevel.high, reason: label);
      expect(alert?.message, isNot(contains('cerca')), reason: label);
    }
    // Un objeto pequeño sin distancia: nada.
    expect(_evaluate(HazardAlertManager(), [withoutDepth('cup')], 0), isNull);
  });

  test('el mismo objeto no se repite antes de 8 s', () {
    final manager = HazardAlertManager();
    expect(_evaluate(manager, [_object()], 0), isNotNull);
    expect(_evaluate(manager, [_object()], 4000), isNull);
    expect(_evaluate(manager, [_object()], 7900), isNull);
    expect(_evaluate(manager, [_object()], 8000), isNotNull);
  });

  test('pausa mínima de 3 s entre avisos distintos', () {
    final manager = HazardAlertManager();
    expect(_evaluate(manager, [_object(trackId: 1)], 0)?.trackId, 1);
    expect(_evaluate(manager, [_object(trackId: 2)], 1000), isNull);
    expect(_evaluate(manager, [_object(trackId: 2)], 3000)?.trackId, 2);
  });

  test('con varios peligros avisa del de mayor puntuación', () {
    final alert = _evaluate(HazardAlertManager(), [
      _object(trackId: 1, label: 'person'),
      _object(trackId: 2, label: 'car'),
    ], 0);
    expect(alert!.trackId, 2);
  });

  test('personas, animales y vehículos a un lado no se avisan; un vehículo '
      'que se acerca por un lado sí', () {
    const side = Rect.fromLTRB(0.05, 0.5, 0.3, 0.95);
    for (final label in ['person', 'dog', 'cat', 'car', 'motorcycle']) {
      expect(
        _evaluate(HazardAlertManager(), [
          _object(label: label, box: side, inPath: false),
        ], 0),
        isNull,
        reason: label,
      );
    }
    final coming = _evaluate(HazardAlertManager(), [
      _object(label: 'car', box: side, inPath: false, trend: _approaching),
    ], 0);
    expect(coming?.message, contains('a tu izquierda'));
    // Una persona o un perro que se acercan por un lado: no.
    for (final label in ['person', 'dog']) {
      expect(
        _evaluate(HazardAlertManager(), [
          _object(label: label, box: side, inPath: false, trend: _approaching),
        ], 0),
        isNull,
        reason: label,
      );
    }
    // En el camino, aunque el recuadro quede a un lado: sí.
    expect(
      _evaluate(HazardAlertManager(), [_object(label: 'dog', box: side)], 0),
      isNotNull,
    );
  });

  test('un obstáculo grande a un lado no se avisa, ni aunque parezca '
      'acercarse; en el camino sí', () {
    const side = Rect.fromLTRB(0.05, 0.5, 0.3, 0.95);
    for (final trend in [_noTrend, _approaching]) {
      expect(
        _evaluate(HazardAlertManager(), [
          _object(label: 'bench', box: side, inPath: false, trend: trend),
        ], 0),
        isNull,
      );
    }
    expect(
      _evaluate(HazardAlertManager(), [_object(label: 'bench')], 0),
      isNotNull,
    );
  });

  group('prioridades P0 / P1', () {
    HazardLevel levelOf(MobilityObject object) {
      final snapshot = MobilitySnapshot(
        generation: 1,
        timestamp: epoch,
        objects: [object],
        corridor: _noCorridor,
      );
      return const HazardScorer().assessSnapshot(snapshot).single.level!;
    }

    /// La proximidad con la que [label] queda en «precaución» (cerca, en el
    /// camino, pero todavía no un peligro inmediato).
    double cautionProximity(String label) {
      for (var p = 0.0; p <= 1.0; p += 0.02) {
        if (levelOf(_object(label: label, proximity: p)) ==
            HazardLevel.caution) {
          return p;
        }
      }
      fail('$label nunca queda en precaución');
    }

    test('vehículo cerca en el camino, sin ser peligro: P1 «Atención»', () {
      final p = cautionProximity('motorcycle');
      final alert = _evaluate(HazardAlertManager(), [
        _object(label: 'motorcycle', proximity: p),
      ], 0)!;
      expect(alert.kind, HazardAlertKind.approaching);
      expect(alert.level, HazardAlertLevel.high);
      expect(alert.message, 'Atención, motocicleta al frente.');
    });

    test('con un semáforo a la vista, los vehículos no se avisan en P1; el '
        'P0 sí, y las personas siguen igual', () {
      final p = cautionProximity('motorcycle');
      expect(
        _evaluate(
          HazardAlertManager(),
          [_object(label: 'motorcycle', proximity: p)],
          0,
          trafficLightInView: true,
        ),
        isNull,
      );
      // Un carro que se viene encima en el camino: P0, con o sin semáforo.
      final danger = _evaluate(
        HazardAlertManager(),
        [_object(label: 'car', proximity: 0.95)],
        0,
        trafficLightInView: true,
      )!;
      expect(danger.kind, HazardAlertKind.object);
      expect(danger.level, HazardAlertLevel.critical);
      expect(
        _evaluate(
          HazardAlertManager(),
          [_object(label: 'person', proximity: 0.5)],
          0,
          trafficLightInView: true,
        )?.message,
        'Atención, persona al frente.',
      );
    });

    test('una persona en el camino: P1 si está a pocos pasos o se acerca; '
        'lejos, no', () {
      // A pocos pasos (proximidad 0,5, en precaución): «Atención».
      final near = cautionProximity('person');
      expect(
        levelOf(_object(label: 'person', proximity: 0.5)),
        HazardLevel.caution,
      );
      final alert = _evaluate(HazardAlertManager(), [
        _object(label: 'person', proximity: 0.5),
      ], 0)!;
      expect(alert.kind, HazardAlertKind.approaching);
      expect(alert.level, HazardAlertLevel.high);
      expect(alert.message, 'Atención, persona al frente.');
      // Lejos y sin acercarse: se avisa una sola vez que está ahí.
      final manager = HazardAlertManager();
      expect(
        _evaluate(manager, [
          _object(label: 'person', proximity: 0.2),
        ], 0)?.message,
        'Atención, persona al frente.',
      );
      expect(
        _evaluate(manager, [_object(label: 'person', proximity: 0.2)], 5000),
        isNull,
        reason: 'la misma persona no se repite',
      );
      // Lejos pero acercándose: sí.
      final coming = _evaluate(HazardAlertManager(), [
        _object(label: 'person', proximity: near, trend: _approaching),
      ], 0);
      expect(coming?.level, HazardAlertLevel.high);
      expect(coming?.message, 'Atención, persona acercándose al frente.');
    });

    test('si se vuelve peligro, el P0 llega enseguida (sin esperar)', () {
      final manager = HazardAlertManager();
      final p = cautionProximity('car');
      expect(
        _evaluate(manager, [_object(label: 'car', proximity: p)], 0)?.level,
        HazardAlertLevel.high,
      );
      final danger = _evaluate(manager, [
        _object(label: 'car', proximity: 0.95),
      ], 500)!;
      expect(danger.kind, HazardAlertKind.object);
      expect(danger.level, HazardAlertLevel.critical);
    });

    test('persona que aparece: se avisa al entrar al camino, una vez', () {
      final manager = HazardAlertManager();
      // Aparece a un lado: todavía no.
      expect(
        _evaluate(manager, [
          _object(label: 'person', proximity: 0.2, inPath: false),
        ], 0),
        isNull,
      );
      // Entra al camino: ahora sí.
      expect(
        _evaluate(manager, [
          _object(label: 'person', proximity: 0.2),
        ], 3000)?.message,
        'Atención, persona al frente.',
      );
    });

    test('sillas, carros y demás que aparecen en el camino: se avisan', () {
      // Recién aparecidos: la profundidad aún no los midió.
      MobilityObject appeared(String label, int id) => MobilityObject(
        track: _object(label: label, trackId: id).track,
        proximity: const ObjectProximity.invalid(ProximityStatus.stale),
        corridor: _object().corridor,
      );
      final alert = _evaluate(HazardAlertManager(), [
        appeared('chair', 1),
        appeared('car', 2),
        appeared('chair', 3),
      ], 0)!;
      expect(alert.level, HazardAlertLevel.high);
      expect(alert.message, 'Atención, 2 sillas y automóvil al frente.');
      // Muebles de interiores (P3) y objetos pequeños: no.
      expect(
        _evaluate(HazardAlertManager(), [
          _object(label: 'bed', proximity: 0.2),
          _object(label: 'cup', trackId: 2, proximity: 0.2),
        ], 0),
        isNull,
      );
      expect(announcesOnAppearance('dog'), isTrue);
    });

    test('varias personas que aparecen a la vez: un solo aviso', () {
      final alert = _evaluate(HazardAlertManager(), [
        _object(label: 'person', trackId: 1, proximity: 0.2),
        _object(label: 'person', trackId: 2, proximity: 0.2),
      ], 0)!;
      expect(alert.message, 'Atención, 2 personas al frente.');
    });

    test('señal de pare: P1', () {
      final alert = _evaluate(HazardAlertManager(), [
        _object(label: 'stop sign', proximity: 0.2, inPath: false),
      ], 0)!;
      expect(alert.kind, HazardAlertKind.stopSign);
      expect(alert.level, HazardAlertLevel.high);
      expect(alert.message, 'Señal de pare al frente.');
    });

    test('qué objetos son P1, cuáles P3 y cuáles no van en el recorrido', () {
      for (final label in [
        'person',
        'car',
        'bus',
        'bicycle',
        'bench',
        'chair',
      ]) {
        expect(isHighPriorityObject(label), isTrue, reason: label);
      }
      for (final label in ['dog', 'bed', 'couch', 'cup']) {
        expect(isHighPriorityObject(label), isFalse, reason: label);
      }
      for (final label in notInColombianStreets) {
        expect(isMobilityRelevant(label), isFalse, reason: label);
      }
    });
  });

  test('escaleras: solo tras dos observaciones SegFormer distintas', () {
    final manager = HazardAlertManager();
    // La misma observación repetida en varios frames no basta.
    expect(
      _evaluate(manager, const [], 0, corridor: _corridor(stairs: 0.5)),
      isNull,
    );
    expect(
      _evaluate(manager, const [], 500, corridor: _corridor(stairs: 0.5)),
      isNull,
    );
    final alert = _evaluate(
      manager,
      const [],
      2000,
      corridor: _corridor(stairs: 0.5, observedAt: at(2000)),
    );
    expect(alert?.kind, HazardAlertKind.stairs);
    expect(
      alert?.message,
      'Atención, posible escalón o escalera al frente, muy cerca.',
    );
    // Enfriamiento propio de 20 s.
    expect(
      _evaluate(
        manager,
        const [],
        10000,
        corridor: _corridor(stairs: 0.5, observedAt: at(10000)),
      ),
      isNull,
    );
  });

  test('una observación sin escaleras reinicia la racha', () {
    final manager = HazardAlertManager();
    _evaluate(manager, const [], 0, corridor: _corridor(stairs: 0.5));
    _evaluate(
      manager,
      const [],
      2000,
      corridor: _corridor(stairs: 0, observedAt: at(2000)),
    );
    expect(
      _evaluate(
        manager,
        const [],
        4000,
        corridor: _corridor(stairs: 0.5, observedAt: at(4000)),
      ),
      isNull,
    );
  });

  test('un objeto peligroso tiene prioridad sobre las escaleras', () {
    final manager = HazardAlertManager();
    _evaluate(manager, const [], 0, corridor: _corridor(stairs: 0.5));
    final alert = _evaluate(
      manager,
      [_object()],
      2000,
      corridor: _corridor(stairs: 0.5, observedAt: at(2000)),
    );
    expect(alert?.kind, HazardAlertKind.object);
  });

  group('obstáculos del entorno (SegFormer)', () {
    HazardAlert? twice(
      HazardAlertManager manager,
      CorridorSemantics Function(DateTime) corridor, {
      int startMs = 0,
    }) {
      _evaluate(manager, const [], startMs, corridor: corridor(at(startMs)));
      return _evaluate(
        manager,
        const [],
        startMs + 2000,
        corridor: corridor(at(startMs + 2000)),
      );
    }

    test(
      'poste en la banda cercana: «Cuidado, poste al frente, muy cerca»',
      () {
        final alert = twice(
          HazardAlertManager(),
          (t) => _corridor(pole: 0.1, observedAt: t),
        );
        expect(alert?.kind, HazardAlertKind.obstacle);
        expect(alert?.message, 'Cuidado, poste al frente, muy cerca.');
      },
    );

    test('poste en la banda media: sin «muy cerca»', () {
      final alert = twice(
        HazardAlertManager(),
        (t) => _corridor(pole: 0.1, band: 1, observedAt: t),
      );
      expect(alert?.message, 'Cuidado, poste al frente.');
    });

    test('un poste diminuto o lejano no avisa', () {
      final manager = HazardAlertManager();
      expect(
        twice(manager, (t) => _corridor(pole: 0.03, observedAt: t)),
        isNull,
      );
      expect(
        twice(
          manager,
          (t) => _corridor(pole: 0.5, band: 2, observedAt: t),
          startMs: 5000,
        ),
        isNull,
      );
    });

    test('calzada al frente: posible borde de andén', () {
      final alert = twice(
        HazardAlertManager(),
        (t) => _corridor(road: 0.5, observedAt: t),
      );
      expect(alert?.kind, HazardAlertKind.road);
      // A los pies (banda cercana): P0.
      expect(alert?.level, HazardAlertLevel.critical);
      expect(
        alert?.message,
        'Cuidado, calzada justo al frente: puede haber un borde de andén. '
        'Detente y tantea con el bastón.',
      );
      // Más adelante (banda media): P1, para prepararse.
      final ahead = twice(
        HazardAlertManager(),
        (t) => _corridor(road: 0.5, band: 1, observedAt: t),
      );
      expect(ahead?.level, HazardAlertLevel.high);
      expect(
        ahead?.message,
        'Atención, más adelante se acaba el andén y empieza la calzada.',
      );
    });

    test('prioridad: escaleras, luego obstáculo, luego calzada', () {
      final manager = HazardAlertManager();
      CorridorSemantics all(DateTime t) =>
          _corridor(stairs: 0.3, pole: 0.1, road: 0.4, observedAt: t);
      expect(twice(manager, all)?.kind, HazardAlertKind.stairs);
      expect(
        _evaluate(manager, const [], 5000, corridor: all(at(5000)))?.kind,
        HazardAlertKind.obstacle,
      );
      expect(
        _evaluate(manager, const [], 8000, corridor: all(at(8000)))?.kind,
        HazardAlertKind.road,
      );
    });

    test(
      'acercándose a un poste: aviso lejos y otro «muy cerca» sin esperar 10 s',
      () {
        final manager = HazardAlertManager();
        // Banda media (unos metros delante): primer aviso.
        final far = twice(
          manager,
          (t) => _corridor(pole: 0.1, band: 1, observedAt: t),
        );
        expect(far?.message, 'Cuidado, poste al frente.');
        // 4 s después ya está en la banda cercana: segundo aviso inmediato.
        final close = _evaluate(
          manager,
          const [],
          6000,
          corridor: _corridor(pole: 0.2, observedAt: at(6000)),
        );
        expect(close?.message, 'Cuidado, poste al frente, muy cerca.');
        // Y no se repite «muy cerca» en bucle.
        expect(
          _evaluate(
            manager,
            const [],
            9500,
            corridor: _corridor(pole: 0.2, observedAt: at(9500)),
          ),
          isNull,
        );
      },
    );

    test('el mismo poste no se repite antes de 10 s', () {
      final manager = HazardAlertManager();
      CorridorSemantics pole(DateTime t) => _corridor(pole: 0.1, observedAt: t);
      expect(twice(manager, pole), isNotNull);
      expect(
        _evaluate(manager, const [], 6000, corridor: pole(at(6000))),
        isNull,
      );
      expect(
        _evaluate(manager, const [], 12000, corridor: pole(at(12000))),
        isNotNull,
      );
    });
  });

  test('reset olvida enfriamientos y rachas', () {
    final manager = HazardAlertManager();
    expect(_evaluate(manager, [_object()], 0), isNotNull);
    manager.reset();
    expect(_evaluate(manager, [_object()], 100), isNotNull);
  });

  test('nunca anuncia que el camino está libre', () {
    final manager = HazardAlertManager();
    for (var i = 0; i < 20; i++) {
      final alert = _evaluate(manager, [_object(inPath: false)], i * 1000);
      expect(alert, isNull);
    }
  });

  group('órdenes de voz para los avisos', () {
    VoiceIntent intent(String heard) => parseVoiceCommand(heard).intent;
    test('silenciar y activar los avisos, distinto de las indicaciones', () {
      expect(intent('silencia los avisos'), VoiceIntent.muteAlerts);
      expect(intent('desactiva las alertas'), VoiceIntent.muteAlerts);
      expect(intent('apaga los avisos'), VoiceIntent.muteAlerts);
      expect(intent('calla la cámara'), VoiceIntent.muteAlerts);
      expect(intent('activa los avisos'), VoiceIntent.unmuteAlerts);
      expect(intent('enciende las alertas'), VoiceIntent.unmuteAlerts);
      // Las indicaciones de la ruta siguen siendo otra orden.
      expect(intent('silencia las indicaciones'), VoiceIntent.muteGuidance);
      expect(intent('activa la voz'), VoiceIntent.unmuteGuidance);
      expect(intent('activa las indicaciones'), VoiceIntent.unmuteGuidance);
    });
  });
}
