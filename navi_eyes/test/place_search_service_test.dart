import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/models/place_search_result.dart';
import 'package:navi_eyes/services/navigation/place_search_service.dart';
import 'package:navi_eyes/services/navigation/routing_service.dart';

const place = {
  'displayName': 'Universidad',
  'latitude': 4.15,
  'longitude': -73.63,
  'context': 'Villavicencio, Meta',
  'provider': 'heigit-pelias',
};

void main() {
  for (final query in [
    'centro comercial',
    'centro comercial Bogotá',
    'Universidad Cooperativa Medellín',
    'Aeropuerto Bogotá',
    'Parque del Café Quindío',
  ]) {
    test('envía consulta completa con bias opcional: $query', () async {
      final transport = _Transport();
      await _service(transport).search(
        query,
        location: PlaceSearchLocation(latitude: 4.15, longitude: -73.63),
      );
      expect(transport.bodySent, {
        'text': query,
        'location': {'latitude': 4.15, 'longitude': -73.63},
      });
      expect(transport.calls, 1);
    });
  }
  for (final value in [
    91.0,
    -91.0,
    double.nan,
    double.infinity,
    double.negativeInfinity,
  ]) {
    test('bias rechaza latitud $value', () {
      expect(
        () => PlaceSearchLocation(latitude: value, longitude: 0),
        throwsFormatException,
      );
    });
  }
  for (final value in [
    181.0,
    -181.0,
    double.nan,
    double.infinity,
    double.negativeInfinity,
  ]) {
    test('bias rechaza longitud $value', () {
      expect(
        () => PlaceSearchLocation(latitude: 0, longitude: value),
        throwsFormatException,
      );
    });
  }
  test('parsing y conversión preservan nombre y coordenadas sin historial', () {
    final result = PlaceSearchResult.fromJson(place);
    final destination = result.toDestination();
    expect(destination.name, result.displayName);
    expect(destination.latitude, 4.15);
    expect(destination.longitude, -73.63);
    expect(result.context, 'Villavicencio, Meta');
  });
  for (final invalid in [91.0, double.nan, double.infinity]) {
    test('rechaza latitud $invalid', () {
      expect(
        () => PlaceSearchResult.fromJson({...place, 'latitude': invalid}),
        throwsArgumentError,
      );
    });
  }
  test('rechaza longitud fuera de rango y proveedor vacío', () {
    expect(
      () => PlaceSearchResult.fromJson({...place, 'longitude': -181}),
      throwsArgumentError,
    );
    expect(
      () => PlaceSearchResult.fromJson({...place, 'provider': ''}),
      throwsFormatException,
    );
  });
  test('envía solo texto al endpoint HTTPS, no GPS ni clave', () async {
    final transport = _Transport(
      body:
          '{"results":[{"displayName":"Universidad","latitude":4.15,"longitude":-73.63,"provider":"heigit-pelias"}]}',
    );
    final results = await _service(transport).search('  Universidad  ');
    expect(results.single.toDestination().longitude, -73.63);
    expect(transport.bodySent, {'text': 'Universidad'});
    expect(transport.headersSent, {'content-type': 'application/json'});
  });
  test('sin resultados devuelve lista vacía', () async {
    expect(await _service(_Transport()).search('Biblioteca'), isEmpty);
  });
  test('sin configuración y texto inválido no envían peticiones', () async {
    final transport = _Transport();
    await expectLater(
      ProxyPlaceSearchService(transport: transport).search('Universidad'),
      throwsA(isA<PlaceSearchException>()),
    );
    for (final text in ['', 'ab', 'a' * 201]) {
      await expectLater(
        _service(transport).search(text),
        throwsA(isA<PlaceSearchException>()),
      );
    }
    expect(transport.calls, 0);
    expect(
      () => ProxyPlaceSearchService(endpoint: Uri.parse('http://example.test')),
      throwsArgumentError,
    );
  });
  for (final error in [
    const SocketException('private URL'),
    TimeoutException('private detail'),
  ]) {
    test('controla ${error.runtimeType} sin exponer detalles', () async {
      await expectLater(
        _service(_Transport(error: error)).search('Universidad'),
        throwsA(
          isA<PlaceSearchException>().having(
            (e) => e.message,
            'mensaje',
            isNot(contains('private')),
          ),
        ),
      );
    });
  }
  for (final status in [429, 502, 504]) {
    test('controla HTTP $status sin cuerpo upstream', () async {
      await expectLater(
        _service(
          _Transport(status: status, body: 'secret'),
        ).search('Universidad'),
        throwsA(
          isA<PlaceSearchException>().having(
            (e) => e.message,
            'mensaje',
            isNot(contains('secret')),
          ),
        ),
      );
    });
  }
  for (final body in [
    'not json',
    '{}',
    '{"results":[{}]}',
    '{"results":[{"displayName":"X","latitude":91,"longitude":0,"provider":"heigit-pelias"}]}',
  ]) {
    test('controla resultado malformado $body', () async {
      await expectLater(
        _service(_Transport(body: body)).search('Universidad'),
        throwsA(isA<PlaceSearchException>()),
      );
    });
  }
}

ProxyPlaceSearchService _service(_Transport transport) =>
    ProxyPlaceSearchService(
      endpoint: Uri.parse('https://proxy.example.test/v1/places:search'),
      transport: transport,
    );

class _Transport implements RoutingTransport {
  _Transport({this.body = '{"results":[]}', this.status = 200, this.error});
  final String body;
  final int status;
  final Object? error;
  int calls = 0;
  Map<String, Object?>? bodySent;
  Map<String, String>? headersSent;
  @override
  Future<RoutingTransportResponse> postJson(
    Uri uri, {
    required Map<String, String> headers,
    required Map<String, Object?> body,
  }) async {
    calls++;
    bodySent = body;
    headersSent = headers;
    if (error != null) throw error!;
    return RoutingTransportResponse(status, this.body);
  }
}
