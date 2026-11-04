import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/models/detected_object.dart';
import 'package:navi_eyes/models/traffic_light_observation.dart';
import 'package:navi_eyes/services/traffic_light/traffic_light_announcer.dart';
import 'package:navi_eyes/services/voice/voice_commands.dart';

import 'support/mobility_fixtures.dart';

const _front = Rect.fromLTRB(0.45, 0.1, 0.55, 0.35);
const _left = Rect.fromLTRB(0.05, 0.1, 0.2, 0.4);

DetectedObject _light(
  TrafficLightState state, {
  Rect box = _front,
  bool pedestrian = false,
}) => detected('traffic light', box).copyWith(
  trafficLight: TrafficLightObservation(
    state: state,
    pedestrian: pedestrian,
    probability: 0.95,
    probabilities: const [],
  ),
);

void main() {
  test('las frases del semáforo se precargan tal como se dicen', () {
    final phrases = trafficLightPhrases();
    for (final pedestrian in [false, true]) {
      for (final state in [TrafficLightState.red, TrafficLightState.green]) {
        for (final box in [_front, _left]) {
          final a = TrafficLightAnnouncer()
            ..observe([_light(state, box: box, pedestrian: pedestrian)], at(0))
            ..observe(
              [_light(state, box: box, pedestrian: pedestrian)],
              at(450),
            );
          final message = a.take(at(450))!.message;
          expect(phrases, contains(message), reason: message);
        }
      }
    }
  });

  group('TrafficLightAnnouncer', () {
    test('no anuncia con una sola observación', () {
      final a = TrafficLightAnnouncer()
        ..observe([_light(TrafficLightState.red)], at(0));
      expect(a.take(at(0)), isNull);
    });

    test('anuncia el rojo estable con la instrucción de esperar', () {
      final a = TrafficLightAnnouncer()
        ..observe([_light(TrafficLightState.red)], at(0))
        ..observe([_light(TrafficLightState.red)], at(450));
      final announcement = a.take(at(450))!;
      expect(announcement.state, TrafficLightState.red);
      expect(announcement.message, contains('rojo al frente'));
      expect(announcement.message, contains('no cruces'));
      // Ya dicho: no se repite enseguida.
      a.observe([_light(TrafficLightState.red)], at(900));
      expect(a.take(at(900)), isNull);
    });

    test('anuncia el cambio de color', () {
      final a = TrafficLightAnnouncer();
      for (final ms in [0, 450]) {
        a.observe([_light(TrafficLightState.red)], at(ms));
      }
      a.take(at(450));
      a.observe([_light(TrafficLightState.green)], at(900));
      expect(a.take(at(900)), isNull, reason: 'un solo cuadro verde');
      a.observe([_light(TrafficLightState.green)], at(1350));
      final announcement = a.take(at(1350))!;
      expect(announcement.changed, isTrue);
      expect(announcement.message, contains('cambió a verde'));
    });

    test('recuerda el mismo color pasado el tiempo de repetición', () {
      final a = TrafficLightAnnouncer();
      a
        ..observe([_light(TrafficLightState.red)], at(0))
        ..observe([_light(TrafficLightState.red)], at(450));
      expect(a.take(at(450)), isNotNull);
      a.observe([_light(TrafficLightState.red)], at(20450));
      expect(a.take(at(20450)), isNotNull);
    });

    test('un cuadro con otro color reinicia la racha', () {
      final a = TrafficLightAnnouncer()
        ..observe([_light(TrafficLightState.red)], at(0))
        ..observe([_light(TrafficLightState.green)], at(450));
      expect(a.take(at(450)), isNull);
    });

    test('los semáforos sin luz no se anuncian', () {
      final a = TrafficLightAnnouncer();
      for (final ms in [0, 450, 900]) {
        a.observe([_light(TrafficLightState.off)], at(ms));
      }
      expect(a.take(at(900)), isNull);
      expect(a.current, isNull);
    });

    test('tras perderlo de vista un rato, vuelve a decir el mismo color', () {
      final a = TrafficLightAnnouncer()
        ..observe([_light(TrafficLightState.red)], at(0))
        ..observe([_light(TrafficLightState.red)], at(450));
      a.take(at(450));
      a.observe(const [], at(1000));
      a.observe(const [], at(8000));
      a
        ..observe([_light(TrafficLightState.red)], at(8450))
        ..observe([_light(TrafficLightState.red)], at(8900));
      final again = a.take(at(8900))!;
      expect(again.changed, isFalse);
    });
  });

  test('el semáforo principal es el del frente', () {
    final big = _light(TrafficLightState.green, box: _left);
    final front = _light(TrafficLightState.red);
    expect(mainTrafficLight([big, front]), same(front));
    expect(mainTrafficLight([_light(TrafficLightState.off)]), isNull);
  });

  group('semáforos peatonales', () {
    test('el peatonal tiene prioridad sobre el vehicular', () {
      final cars = _light(TrafficLightState.green);
      final walk = _light(
        TrafficLightState.red,
        box: const Rect.fromLTRB(0.45, 0.35, 0.55, 0.5),
        pedestrian: true,
      );
      expect(mainTrafficLight([cars, walk]), same(walk));
    });

    test('anuncia el peatonal en verde con turno de cruzar y precaución', () {
      final a = TrafficLightAnnouncer()
        ..observe([_light(TrafficLightState.green, pedestrian: true)], at(0))
        ..observe([_light(TrafficLightState.green, pedestrian: true)], at(450));
      final announcement = a.take(at(450))!;
      expect(announcement.pedestrian, isTrue);
      expect(announcement.message, contains('Semáforo peatonal en verde'));
      expect(announcement.message, contains('precaución'));
    });

    test('mientras suena el rojo, solo un cambio de color se anuncia', () {
      TrafficLightAnnouncer seen(
        TrafficLightAnnouncer a,
        TrafficLightState s,
        int ms,
      ) => a..observe([_light(s, pedestrian: true)], at(ms));
      final a = TrafficLightAnnouncer();
      seen(seen(a, TrafficLightState.red, 0), TrafficLightState.red, 450);
      expect(a.take(at(450))!.state, TrafficLightState.red);
      // Sigue en rojo: el recordatorio no corta lo que suena.
      seen(a, TrafficLightState.red, 30000);
      expect(a.take(at(30000), onlyChange: true), isNull);
      // Cambia a verde: se dice ya, como cambio.
      seen(
        seen(a, TrafficLightState.green, 30450),
        TrafficLightState.green,
        30900,
      );
      final green = a.take(at(30900), onlyChange: true)!;
      expect(green.state, TrafficLightState.green);
      expect(green.changed, isTrue);
      expect(green.message, contains('cambió a verde'));
    });

    test('con vehículos a la vista, la frase los menciona', () {
      TrafficLightAnnouncement light(TrafficLightState state) =>
          TrafficLightAnnouncement(
            state: state,
            pedestrian: true,
            message: 'Semáforo peatonal en ${state.spanishLabel} al frente.',
            changed: false,
          );
      expect(
        trafficLightWithVehicles(light(TrafficLightState.red)),
        'Semáforo peatonal en rojo al frente. Veo vehículos en la vía.',
      );
      expect(
        trafficLightWithVehicles(light(TrafficLightState.green)),
        'Semáforo peatonal en verde al frente. Ojo: aún veo vehículos cerca.',
      );
    });

    test('peatonal en rojo: esperar', () {
      expect(
        trafficLightMessage(
          TrafficLightState.red,
          HorizontalPosition.center,
          pedestrian: true,
        ),
        contains('Espera'),
      );
    });

    test('pasar de vehicular a peatonal no se dice como cambio de color', () {
      final a = TrafficLightAnnouncer();
      for (final ms in [0, 450]) {
        a.observe([_light(TrafficLightState.red)], at(ms));
      }
      a.take(at(450));
      for (final ms in [900, 1350]) {
        a.observe([_light(TrafficLightState.red, pedestrian: true)], at(ms));
      }
      final announcement = a.take(at(1350))!;
      expect(announcement.changed, isFalse);
      expect(announcement.message, contains('peatonal'));
    });
  });

  group('peatonal primero; sin él, el de carros desde quien camina', () {
    test('con un peatonal encendido no se menciona el de carros', () {
      // El de carros es mucho más grande y está al frente; el peatonal, a un
      // lado y pequeño: igual manda el peatonal.
      final cars = _light(
        TrafficLightState.green,
        box: const Rect.fromLTRB(0.3, 0.05, 0.7, 0.5),
      );
      final walk = _light(
        TrafficLightState.red,
        box: const Rect.fromLTRB(0.05, 0.3, 0.1, 0.4),
        pedestrian: true,
      );
      expect(mainTrafficLight([cars, walk]), same(walk));
      final a = TrafficLightAnnouncer()
        ..observe([cars, walk], at(0))
        ..observe([cars, walk], at(450));
      final announcement = a.take(at(450))!;
      expect(announcement.conflict, isFalse, reason: 'distinto tipo');
      expect(announcement.message, startsWith('Semáforo peatonal en rojo'));
      expect(announcement.message, isNot(contains('carros que')));
      expect(announcement.message, isNot(contains(noPedestrianLight)));
    });

    test('peatonal apagado: se lee el de carros que tiene de frente', () {
      final cars = _light(TrafficLightState.red);
      final unlit = _light(
        TrafficLightState.off,
        box: const Rect.fromLTRB(0.45, 0.35, 0.55, 0.5),
        pedestrian: true,
      );
      expect(mainTrafficLight([cars, unlit]), same(cars));
    });

    test('de carros al frente en verde: cruzar con el tráfico paralelo', () {
      final message = trafficLightMessage(
        TrafficLightState.green,
        HorizontalPosition.center,
      );
      expect(message, startsWith(noPedestrianLight));
      expect(message, contains('en tu misma dirección avanzan'));
      expect(message, contains('mucha precaución'));
    });

    test('de carros al frente en rojo o amarillo: esperar', () {
      final red = trafficLightMessage(
        TrafficLightState.red,
        HorizontalPosition.center,
      );
      expect(red, contains('pueden estar pasando'));
      expect(red, contains('no cruces'));
      expect(
        trafficLightMessage(
          TrafficLightState.yellow,
          HorizontalPosition.center,
        ),
        contains('espera'),
      );
    });

    test('de carros a un lado: solo el color, sin decir si cruzar', () {
      for (final state in [TrafficLightState.red, TrafficLightState.green]) {
        for (final side in [
          HorizontalPosition.left,
          HorizontalPosition.right,
        ]) {
          final message = trafficLightMessage(state, side);
          expect(message, contains('No sé a qué calle corresponde'));
          expect(message, isNot(contains('cruces')));
          expect(message, isNot(contains('turno')));
          expect(message, isNot(contains('Si vas a cruzar')));
        }
      }
    });

    test('un semáforo sin luz a la vista se dice como tal', () {
      expect(
        trafficLightStatusMessage(null, unlitSeen: true),
        unlitTrafficLightMessage,
      );
      expect(trafficLightStatusMessage(null), contains('No veo un semáforo'));
    });
  });

  group('seguridad y robustez', () {
    test('rojo y verde a la vez en la misma zona: pide esperar', () {
      final carros = _light(TrafficLightState.green);
      final peatonal = _light(
        TrafficLightState.green,
        box: const Rect.fromLTRB(0.45, 0.35, 0.55, 0.5),
        pedestrian: true,
      );
      final rojo = _light(
        TrafficLightState.red,
        box: const Rect.fromLTRB(0.56, 0.1, 0.6, 0.3),
        pedestrian: true,
      );
      final a = TrafficLightAnnouncer()
        ..observe([carros, peatonal, rojo], at(0))
        ..observe([carros, peatonal, rojo], at(450));
      final announcement = a.take(at(450))!;
      expect(announcement.conflict, isTrue);
      expect(announcement.message, contains('espera'));
      expect(announcement.message, isNot(contains('turno de cruzar:')));
    });

    test('un cuadro suelto sin semáforo no reinicia la racha', () {
      final a = TrafficLightAnnouncer()
        ..observe([_light(TrafficLightState.red)], at(0))
        ..observe(const [], at(450))
        ..observe([_light(TrafficLightState.red)], at(900));
      expect(a.take(at(900)), isNotNull);
    });

    test('sin semáforo más de 1,5 s sí se reinicia', () {
      final a = TrafficLightAnnouncer()
        ..observe([_light(TrafficLightState.red)], at(0))
        ..observe(const [], at(2000))
        ..observe([_light(TrafficLightState.red)], at(2450));
      expect(a.take(at(2450)), isNull);
    });
  });

  test('ningún mensaje dice que es seguro cruzar', () {
    for (final state in [
      TrafficLightState.red,
      TrafficLightState.yellow,
      TrafficLightState.green,
    ]) {
      for (final position in HorizontalPosition.values) {
        for (final pedestrian in [false, true]) {
          final message = trafficLightMessage(
            state,
            position,
            pedestrian: pedestrian,
          ).toLowerCase();
          expect(message, isNot(contains('seguro')));
          expect(message, isNot(contains('libre')));
        }
      }
    }
    expect(
      trafficLightMessage(TrafficLightState.green, HorizontalPosition.center),
      contains('precaución'),
    );
    expect(trafficLightStatusMessage(null), contains('No veo un semáforo'));
    for (final position in HorizontalPosition.values) {
      final message = conflictingLightsMessage(position).toLowerCase();
      expect(message, isNot(contains('seguro')));
    }
  });

  test('órdenes de voz sobre el semáforo', () {
    VoiceIntent intent(String heard) => parseVoiceCommand(heard).intent;
    expect(intent('¿Cómo está el semáforo?'), VoiceIntent.trafficLight);
    expect(intent('de qué color está el semáforo'), VoiceIntent.trafficLight);
    expect(
      intent('qué color tiene el semáforo de enfrente'),
      VoiceIntent.trafficLight,
    );
    expect(intent('¿ya puedo cruzar?'), VoiceIntent.trafficLight);
    expect(intent('qué hay frente a mí'), VoiceIntent.describe);
  });
}
