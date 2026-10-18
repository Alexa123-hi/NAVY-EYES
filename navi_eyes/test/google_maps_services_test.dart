import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/models/navigation_destination.dart';
import 'package:navi_eyes/models/navigation_route.dart';
import 'package:navi_eyes/services/navigation/google_maps_services.dart';
import 'package:navi_eyes/services/navigation/place_search_service.dart';
import 'package:navi_eyes/services/navigation/routing_service.dart';

void main() {
  final destination = NavigationDestination(
    name: 'Universidad',
    latitude: 4.1420,
    longitude: -73.6266,
  );

  group('GooglePlaceSearchService', () {
    test(
      'usa Places (New) con sesgo de ubicación y devuelve resultados',
      () async {
        final transport = _Transport(
          200,
          jsonEncode({
            'places': [
              {
                'displayName': {'text': 'Unicentro Villavicencio'},
                'formattedAddress': 'Av. 40 #26C-10, Villavicencio, Meta',
                'location': {'latitude': 4.1356, 'longitude': -73.6289},
              },
            ],
          }),
        );
        final service = GooglePlaceSearchService(
          apiKey: 'test-key',
          transport: transport,
          get: (_, _) => fail('No debe usar Geocoding si Places responde.'),
        );

        final results = await service.search(
          'unicentro',
          location: PlaceSearchLocation(latitude: 4.14, longitude: -73.62),
        );

        expect(results.single.displayName, 'Unicentro Villavicencio');
        expect(results.single.context, 'Av. 40 #26C-10, Villavicencio, Meta');
        expect(results.single.provider, 'Google Places');
        expect(transport.uri!.host, 'places.googleapis.com');
        expect(transport.headers!['X-Goog-Api-Key'], 'test-key');
        expect(
          transport.headers!['X-Goog-FieldMask'],
          contains('places.location'),
        );
        final bias = transport.body!['locationBias'] as Map;
        expect((bias['circle'] as Map)['center'], {
          'latitude': 4.14,
          'longitude': -73.62,
        });
      },
    );

    test('si Places no está habilitada recurre a Geocoding', () async {
      Uri? geocodeUri;
      final service = GooglePlaceSearchService(
        apiKey: 'test-key',
        geocodingApiKey: 'geo-key',
        transport: _Transport(403, '{}'),
        get: (uri, _) async {
          geocodeUri = uri;
          return RoutingTransportResponse(
            200,
            jsonEncode({
              'status': 'OK',
              'results': [
                {
                  'formatted_address': 'Cra. 33 #15-00, Villavicencio, Meta',
                  'geometry': {
                    'location': {'lat': 4.13, 'lng': -73.61},
                  },
                },
              ],
            }),
          );
        },
      );

      final results = await service.search('carrera 33 15');

      expect(results.single.provider, 'Google Geocoding');
      expect(results.single.latitude, 4.13);
      expect(geocodeUri!.path, '/maps/api/geocode/json');
      expect(geocodeUri!.queryParameters['language'], 'es');
      // Cada API usa su propia clave.
      expect(geocodeUri!.queryParameters['key'], 'geo-key');
    });

    test('Geocoding sin resultados devuelve lista vacía', () async {
      final service = GooglePlaceSearchService(
        apiKey: 'k',
        geocodingApiKey: 'geo-key',
        transport: _Transport(404, '{}'),
        get: (_, _) async =>
            const RoutingTransportResponse(200, '{"status":"ZERO_RESULTS"}'),
      );
      expect(await service.search('zzzzzz'), isEmpty);
    });

    test('sin clave muestra un mensaje claro', () async {
      final service = GooglePlaceSearchService(apiKey: '', geocodingApiKey: '');
      await expectLater(
        service.search('unicentro'),
        throwsA(
          isA<PlaceSearchException>().having(
            (e) => e.message,
            'message',
            contains('clave de Places o Geocoding'),
          ),
        ),
      );
    });
  });

  group('GoogleRoutesService', () {
    test('pide ruta peatonal y la convierte al modelo de NAVI-EYES', () async {
      final transport = _Transport(
        200,
        jsonEncode({
          'routes': [
            {
              'distanceMeters': 850,
              'duration': '640s',
              'polyline': {'encodedPolyline': '_p~iF~ps|U_ulLnnqC_mqNvxq`@'},
              'legs': [
                {
                  'steps': [
                    {
                      'distanceMeters': 300,
                      'staticDuration': '220s',
                      'startLocation': {
                        'latLng': {'latitude': 4.14, 'longitude': -73.62},
                      },
                      'endLocation': {
                        'latLng': {'latitude': 4.141, 'longitude': -73.623},
                      },
                      'navigationInstruction': {
                        'maneuver': 'TURN_LEFT',
                        'instructions': 'Gira a la izquierda en Calle 15',
                      },
                    },
                    {
                      'distanceMeters': 550,
                      'staticDuration': '420s',
                      'startLocation': {
                        'latLng': {'latitude': 4.141, 'longitude': -73.623},
                      },
                      'endLocation': {
                        'latLng': {'latitude': 4.142, 'longitude': -73.6266},
                      },
                    },
                  ],
                },
              ],
            },
          ],
        }),
      );
      final service = GoogleRoutesService(apiKey: 'k', transport: transport);

      final route = await service.walkingRoute(
        origin: const GeoPoint(4.14, -73.62),
        destination: destination,
      );

      expect(transport.uri!.host, 'routes.googleapis.com');
      expect(transport.body!['travelMode'], 'WALK');
      expect(transport.body!['languageCode'], 'es');
      expect(transport.headers!['X-Goog-FieldMask'], contains('polyline'));
      expect(route.distanceMeters, 850);
      expect(route.duration, const Duration(seconds: 640));
      expect(route.geometry, hasLength(3));
      expect(route.steps, hasLength(2));
      expect(route.steps.first.instruction, 'Gira a la izquierda en Calle 15');
      expect(route.steps.first.maneuver, 'TURN_LEFT');
      // Un paso sin instrucción conserva distancia y posición.
      expect(route.steps.last.instruction, 'Continúa.');
      expect(route.steps.last.duration, const Duration(seconds: 420));
    });

    test('sin rutas devuelve un error comprensible', () async {
      final service = GoogleRoutesService(
        apiKey: 'k',
        transport: _Transport(200, '{}'),
      );
      await expectLater(
        service.walkingRoute(
          origin: const GeoPoint(4.14, -73.62),
          destination: destination,
        ),
        throwsA(
          isA<RoutingException>().having(
            (e) => e.message,
            'message',
            contains('No se encontró una ruta'),
          ),
        ),
      );
    });

    test('403 indica revisar Routes API', () async {
      final service = GoogleRoutesService(
        apiKey: 'k',
        transport: _Transport(403, '{}'),
      );
      await expectLater(
        service.walkingRoute(
          origin: const GeoPoint(4.14, -73.62),
          destination: destination,
        ),
        throwsA(
          isA<RoutingException>().having(
            (e) => e.message,
            'message',
            contains('Routes API'),
          ),
        ),
      );
    });

    test('sin clave no está configurado', () {
      expect(GoogleRoutesService(apiKey: '').isConfigured, isFalse);
    });
  });
}

class _Transport implements RoutingTransport {
  _Transport(this.statusCode, this.responseBody);

  final int statusCode;
  final String responseBody;
  Uri? uri;
  Map<String, String>? headers;
  Map<String, Object?>? body;

  @override
  Future<RoutingTransportResponse> postJson(
    Uri uri, {
    required Map<String, String> headers,
    required Map<String, Object?> body,
  }) async {
    this.uri = uri;
    this.headers = headers;
    this.body = body;
    return RoutingTransportResponse(statusCode, responseBody);
  }
}
