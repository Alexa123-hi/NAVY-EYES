import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../config/google_maps_config.dart';
import '../../models/place_search_result.dart';
import '../../models/place_search_location.dart';
export '../../models/place_search_location.dart';
import 'google_maps_services.dart';
import 'routing_service.dart';

abstract interface class PlaceSearchService {
  Future<List<PlaceSearchResult>> search(
    String query, {
    PlaceSearchLocation? location,
  });
}

/// Google Places/Geocoding si hay clave en `secrets.json`; si no, el proxy.
PlaceSearchService createDefaultPlaceSearchService() =>
    GoogleMapsConfig.searchConfigured
    ? GooglePlaceSearchService()
    : ProxyPlaceSearchService.fromEnvironment();

class PlaceSearchException implements Exception {
  const PlaceSearchException(this.message);
  final String message;
  @override
  String toString() => message;
}

class ProxyPlaceSearchService implements PlaceSearchService {
  ProxyPlaceSearchService({Uri? endpoint, RoutingTransport? transport})
    : _endpoint = endpoint,
      _transport = transport ?? const HttpRoutingTransport() {
    if (endpoint != null &&
        (endpoint.scheme != 'https' || !endpoint.hasAuthority)) {
      throw ArgumentError('La búsqueda requiere un endpoint HTTPS.');
    }
  }

  factory ProxyPlaceSearchService.fromEnvironment({
    String searchEndpoint = const String.fromEnvironment(
      'NAVI_EYES_SEARCH_PROXY',
    ),
    String routesEndpoint = const String.fromEnvironment(
      'NAVI_EYES_ROUTES_PROXY',
    ),
  }) {
    final endpoint = searchEndpoint.isNotEmpty
        ? Uri.parse(searchEndpoint)
        : routesEndpoint.isNotEmpty
        ? Uri.parse(
            routesEndpoint,
          ).replace(path: '/v1/places:search', query: '', fragment: '')
        : null;
    return ProxyPlaceSearchService(endpoint: endpoint);
  }

  final Uri? _endpoint;
  final RoutingTransport _transport;

  @override
  Future<List<PlaceSearchResult>> search(
    String query, {
    PlaceSearchLocation? location,
  }) async {
    final text = query.trim();
    if (text.length < 3 || text.length > 200) {
      throw const PlaceSearchException('Escribe entre 3 y 200 caracteres.');
    }
    final endpoint = _endpoint;
    if (endpoint == null) {
      throw const PlaceSearchException(
        'El servicio de búsqueda no está configurado.',
      );
    }
    try {
      final response = await _transport
          .postJson(
            endpoint,
            headers: const {HttpHeaders.contentTypeHeader: 'application/json'},
            body: {
              'text': text,
              if (location != null) 'location': location.toJson(),
            },
          )
          .timeout(const Duration(seconds: 15));
      if (response.statusCode != 200) {
        throw PlaceSearchException(switch (response.statusCode) {
          429 => 'Límite de búsquedas alcanzado. Intenta más tarde.',
          504 => 'La búsqueda tardó demasiado. Intenta nuevamente.',
          _ =>
            'La búsqueda no está disponible. Comprueba Internet e intenta nuevamente.',
        });
      }
      final root = jsonDecode(response.body) as Map<String, dynamic>;
      final results = root['results'] as List<dynamic>;
      if (results.length > 5) {
        throw const FormatException('Demasiados resultados.');
      }
      return List.unmodifiable(
        results.map(
          (item) => PlaceSearchResult.fromJson(item as Map<String, dynamic>),
        ),
      );
    } on PlaceSearchException {
      rethrow;
    } on TimeoutException {
      throw const PlaceSearchException(
        'La búsqueda tardó demasiado. Intenta nuevamente.',
      );
    } on SocketException {
      throw const PlaceSearchException(
        'Sin conexión para buscar. Comprueba Internet.',
      );
    } on Object {
      // Never reflect upstream bodies, URLs or coordinates into the UI/logs.
      throw const PlaceSearchException(
        'Respuesta de búsqueda inválida o servicio no disponible.',
      );
    }
  }
}
