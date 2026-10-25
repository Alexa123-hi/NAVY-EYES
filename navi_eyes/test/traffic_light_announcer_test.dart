import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/models/detected_object.dart';
import 'package:navi_eyes/models/traffic_light_observation.dart';
import 'package:navi_eyes/services/traffic_light/traffic_light_announcer.dart';
import 'package:navi_eyes/services/voice/voice_commands.dart';

import 'support/mobility_fixtures.dart';

const _front = Rect.fromLTRB(0.45, 0.1, 0.55, 0.35);
const _left = Rect.fromLTRB(0.05, 0.1, 0.2, 0.4);

DetectedObject _light(TrafficLightState state, {Rect box = _front}) =>
    detected('traffic light', box).copyWith(
      trafficLight: TrafficLightObservation(
        state: state,
        probability: 0.95,
        probabilities: const [],
      ),
    );

void main() {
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

  test('ningún mensaje dice que es seguro cruzar', () {
    for (final state in [
      TrafficLightState.red,
      TrafficLightState.yellow,
      TrafficLightState.green,
    ]) {
      for (final position in HorizontalPosition.values) {
        final message = trafficLightMessage(state, position).toLowerCase();
        expect(message, isNot(contains('seguro')));
        expect(message, isNot(contains('libre')));
      }
    }
    expect(
      trafficLightMessage(TrafficLightState.green, HorizontalPosition.center),
      contains('precaución'),
    );
    expect(trafficLightStatusMessage(null), contains('No veo un semáforo'));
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
