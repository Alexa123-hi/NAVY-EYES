import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/config/voice_config.dart';
import 'package:navi_eyes/services/navigation/routing_service.dart';
import 'package:navi_eyes/services/voice/voice_output.dart';

/// La voz de Ethan es un requisito de regresión: Google Cloud TTS con
/// `es-US-Chirp-HD-D` y `GOOGLE_TTS_API_KEY` (confirmada en el teléfono).
void main() {
  group('voz de Ethan (Google Cloud TTS)', () {
    test('la configuración de la voz es la confirmada', () {
      expect(VoiceConfig.voiceName, 'es-US-Chirp-HD-D');
      expect(VoiceConfig.languageCode, 'es-US');
      expect(VoiceConfig.speakingRate, 1.0);
    });

    test('pide exactamente esa voz, en MP3 y sin pitch', () async {
      final transport = _Transport(200);
      final tts = CloudTtsOutput(apiKey: 'tts', transport: transport);
      final audio = await tts.synthesize(
        'Hola, soy Ethan. Estoy listo para ayudarte con NAVI-EYES.',
      );
      expect(audio, [1, 2, 3]);
      expect(transport.keysUsed, ['tts']);
      final body = transport.bodies.single;
      expect(body['voice'], {
        'languageCode': 'es-US',
        'name': 'es-US-Chirp-HD-D',
      });
      expect(body['audioConfig'], {
        'audioEncoding': 'MP3',
        'speakingRate': 1.0,
      });
    });

    test('la clave del mapa nunca se usa para la voz', () {
      final source = File('lib/config/voice_config.dart').readAsStringSync();
      expect(source, isNot(contains('GoogleMapsConfig')));
      expect(source, isNot(contains('GOOGLE_MAPS_API_KEY')));
      expect(
        File('lib/services/voice/voice_output.dart').readAsStringSync(),
        isNot(contains('mapsApiKey')),
      );
    });

    test('sin clave no llama a Google (la app usa la voz del teléfono)', () {
      final transport = _Transport(200);
      final tts = CloudTtsOutput(apiKey: '', transport: transport);
      expect(tts.configured, isFalse);
      expect(tts.synthesize('Hola.'), throwsA(isA<HttpException>()));
      expect(transport.keysUsed, isEmpty);
    });

    test('si Google falla, el error dice el motivo pero no la clave', () {
      final tts = CloudTtsOutput(
        apiKey: 'clave-secreta',
        transport: _Transport(403),
      );
      expect(
        tts.synthesize('Hola.'),
        throwsA(
          isA<HttpException>().having(
            (e) => e.toString(),
            'mensaje',
            allOf(
              contains('403 PERMISSION_DENIED SERVICE_DISABLED'),
              isNot(contains('clave-secreta')),
            ),
          ),
        ),
      );
    });

    test(
      'las frases preparadas quedan listas y no se vuelven a pedir',
      () async {
        final transport = _Transport(200);
        final tts = CloudTtsOutput(apiKey: 'tts', transport: transport);
        const alert = 'Cuidado, persona al frente, cerca.';
        expect(tts.isReady(alert), isFalse);
        await tts.prepare([alert, 'Atención, perro al frente.']);
        expect(tts.isReady(alert), isTrue);
        expect(transport.keysUsed, hasLength(2));
        await tts.prepare([alert]);
        await tts.synthesize(alert);
        expect(transport.keysUsed, hasLength(2));
      },
    );

    test('sin red, preparar no falla: deja de intentar', () async {
      final transport = _Transport(503);
      final tts = CloudTtsOutput(apiKey: 'tts', transport: transport);
      await tts.prepare([
        'Atención, perro al frente.',
        'Atención, gato al frente.',
      ]);
      expect(tts.isReady('Atención, perro al frente.'), isFalse);
      expect(transport.keysUsed, hasLength(1));
    });

    test('una frase ya pedida no se vuelve a pedir', () async {
      final transport = _Transport(200);
      final tts = CloudTtsOutput(apiKey: 'tts', transport: transport);
      await tts.synthesize('Gira a la derecha.');
      await tts.synthesize('Gira a la derecha.');
      expect(transport.keysUsed, hasLength(1));
    });

    test('dos pedidos a la vez de la misma frase hacen una sola llamada', () async {
      final transport = _Transport(200);
      final tts = CloudTtsOutput(apiKey: 'tts', transport: transport);
      await Future.wait([
        tts.synthesize('Semáforo peatonal en rojo al frente.'),
        tts.synthesize('Semáforo peatonal en rojo al frente.'),
      ]);
      expect(transport.keysUsed, hasLength(1));
    });

    test('el audio guardado sirve en el siguiente arranque, sin red', () async {
      final dir = await Directory.systemTemp.createTemp('ethan-voice-');
      addTearDown(() => dir.delete(recursive: true));
      FileSpeechAudioStore store() =>
          FileSpeechAudioStore(directory: () async => dir);
      const light = 'Semáforo peatonal en verde al frente.';

      final first = CloudTtsOutput(
        apiKey: 'tts',
        transport: _Transport(200),
        store: store(),
      );
      await first.prepare([light]);
      // Se escribe por detrás.
      await Future<void>.delayed(const Duration(milliseconds: 100));

      final offline = _Transport(503);
      final second = CloudTtsOutput(
        apiKey: 'tts',
        transport: offline,
        store: store(),
      );
      await second.prepare(const []);
      expect(second.isReady(light), isTrue);
      expect(await second.synthesize(light), [1, 2, 3]);
      expect(offline.keysUsed, isEmpty);
    });
  });
}

/// Google Cloud TTS de mentira.
class _Transport implements RoutingTransport {
  _Transport(this.status);

  final int status;
  final keysUsed = <String>[];
  final bodies = <Map<String, Object?>>[];

  @override
  Future<RoutingTransportResponse> postJson(
    Uri uri, {
    required Map<String, String> headers,
    required Map<String, Object?> body,
  }) async {
    keysUsed.add(headers['X-Goog-Api-Key']!);
    bodies.add(body);
    if (status == 200) {
      return RoutingTransportResponse(
        200,
        jsonEncode({
          'audioContent': base64Encode([1, 2, 3]),
        }),
      );
    }
    return RoutingTransportResponse(
      status,
      jsonEncode({
        'error': {
          'code': status,
          'message': 'Detalle con el proyecto 123',
          'status': 'PERMISSION_DENIED',
          'details': [
            {'reason': 'SERVICE_DISABLED'},
          ],
        },
      }),
    );
  }
}
