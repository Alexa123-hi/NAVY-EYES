import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../config/google_maps_config.dart';
import '../../models/navigation_destination.dart';
import '../../models/navigation_route.dart';
import '../../models/place_search_result.dart';
import 'place_search_service.dart';
import 'routing_service.dart';

/// GET mínimo para Geocoding; inyectable en tests.
typedef GoogleGet =
    Future<RoutingTransportResponse> Function(
      Uri uri,
      Map<String, String> headers,
    );

Future<RoutingTransportResponse> _httpGet(
  Uri uri,
  Map<String, String> headers,
) async {
  const timeout = HttpRoutingTransport.timeout;
  final client = HttpClient()..connectionTimeout = timeout;
  try {
    final request = await client.getUrl(uri).timeout(timeout);
    headers.forEach(request.headers.set);
    final response = await request.close().timeout(timeout);
    return RoutingTransportResponse(
      response.statusCode,
      await response.transform(utf8.decoder).join().timeout(timeout),
    );
  } finally {
    client.close(force: true);
  }
}

/// Búsqueda con Places API (New) «Text Search»; si Places no está habilitada
/// para la clave (403/404), recurre a Geocoding API.
class GooglePlaceSearchService implements PlaceSearchService {
  GooglePlaceSearchService({
    String? apiKey,
    String? geocodingApiKey,
    RoutingTransport? transport,
    GoogleGet? get,
  }) : _apiKey = apiKey ?? GoogleMapsConfig.placesApiKey,
       _geocodingApiKey = geocodingApiKey ?? GoogleMapsConfig.geocodingApiKey,
       _transport = transport ?? const HttpRoutingTransport(),
       _get = get ?? _httpGet;

  static final _placesUri = Uri.parse(
    'https://places.googleapis.com/v1/places:searchText',
  );
  static const _maxResults = 5;

  /// Sesgo de búsqueda alrededor del usuario; no excluye otras ciudades.
  static const _biasRadiusMeters = 30000.0;

  /// Clave de Places API.
  final String _apiKey;
  final String _geocodingApiKey;
  final RoutingTransport _transport;
  final GoogleGet _get;

  @override
  Future<List<PlaceSearchResult>> search(
    String query, {
    PlaceSearchLocation? location,
  }) async {
    final text = query.trim();
    if (text.length < 3 || text.length > 200) {
      throw const PlaceSearchException('Escribe entre 3 y 200 caracteres.');
    }
    if (_apiKey.isEmpty && _geocodingApiKey.isEmpty) {
      throw const PlaceSearchException(
        'Falta la clave de Places o Geocoding (secrets.json).',
      );
    }
    try {
      if (_apiKey.isNotEmpty) {
        final places = await _places(text, location);
        if (places != null) return places;
      }
      if (_geocodingApiKey.isEmpty) {
        throw const PlaceSearchException(
          'Google rechazó la búsqueda. Revisa que la clave de Places esté '
          'habilitada para Places API (New).',
        );
      }
      return await _geocode(text, location);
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
      // No se reflejan cuerpos, URLs ni coordenadas en la interfaz.
      throw const PlaceSearchException(
        'Respuesta de búsqueda inválida o servicio no disponible.',
      );
    }
  }

  /// `null` = Places no disponible para esta clave; probar Geocoding.
  Future<List<PlaceSearchResult>?> _places(
    String text,
    PlaceSearchLocation? location,
  ) async {
    final response = await _transport
        .postJson(
          _placesUri,
          headers: {
            ...GoogleMapsConfig.headers(_apiKey),
            HttpHeaders.contentTypeHeader: 'application/json',
            'X-Goog-FieldMask':
                'places.displayName,places.formattedAddress,places.location',
          },
          body: {
            'textQuery': text,
            'languageCode': 'es',
            'pageSize': _maxResults,
            if (location != null)
              'locationBias': {
                'circle': {
                  'center': location.toJson(),
                  'radius': _biasRadiusMeters,
                },
              },
          },
        )
        .timeout(const Duration(seconds: 15));
    if (response.statusCode == 403 || response.statusCode == 404) return null;
    _throwForStatus(response.statusCode);
    final root = jsonDecode(response.body) as Map<String, dynamic>;
    final places = (root['places'] as List<dynamic>?) ?? const [];
    return List.unmodifiable(
      places.take(_maxResults).map((raw) {
        final place = raw as Map<String, dynamic>;
        final name = (place['displayName'] as Map<String, dynamic>?)?['text'];
        final address = place['formattedAddress'] as String?;
        final point = place['location'] as Map<String, dynamic>;
        return PlaceSearchResult(
          displayName: (name as String?) ?? address ?? 'Lugar sin nombre',
          latitude: (point['latitude'] as num).toDouble(),
          longitude: (point['longitude'] as num).toDouble(),
          context: address != null && address != name ? address : null,
          provider: 'Google Places',
        );
      }),
    );
  }

  Future<List<PlaceSearchResult>> _geocode(
    String text,
    PlaceSearchLocation? location,
  ) async {
    final uri = Uri.https('maps.googleapis.com', '/maps/api/geocode/json', {
      'address': text,
      'language': 'es',
      'key': _geocodingApiKey,
      if (location != null)
        // Sesgo aproximado (~0.3° ≈ 30 km), no un límite.
        'bounds':
            '${location.latitude - 0.3},${location.longitude - 0.3}|'
            '${location.latitude + 0.3},${location.longitude + 0.3}',
    });
    final response = await _get(
      uri,
      GoogleMapsConfig.headers(_geocodingApiKey),
    ).timeout(const Duration(seconds: 15));
    _throwForStatus(response.statusCode);
    final root = jsonDecode(response.body) as Map<String, dynamic>;
    final status = root['status'] as String?;
    if (status == 'ZERO_RESULTS') return const [];
    if (status == 'REQUEST_DENIED') {
      throw const PlaceSearchException(
        'Google rechazó la búsqueda. Revisa que Places API (New) o Geocoding '
        'API estén habilitadas para la clave.',
      );
    }
    if (status == 'OVER_QUERY_LIMIT') {
      throw const PlaceSearchException(
        'Límite de búsquedas alcanzado. Intenta más tarde.',
      );
    }
    if (status != 'OK') throw const FormatException('Estado inesperado.');
    final results = root['results'] as List<dynamic>;
    return List.unmodifiable(
      results.take(_maxResults).map((raw) {
        final result = raw as Map<String, dynamic>;
        final point =
            (result['geometry'] as Map<String, dynamic>)['location']
                as Map<String, dynamic>;
        return PlaceSearchResult(
          displayName: result['formatted_address'] as String,
          latitude: (point['lat'] as num).toDouble(),
          longitude: (point['lng'] as num).toDouble(),
          provider: 'Google Geocoding',
        );
      }),
    );
  }

  static void _throwForStatus(int statusCode) {
    if (statusCode == 200) return;
    throw PlaceSearchException(switch (statusCode) {
      400 => 'La búsqueda fue rechazada. Revisa el texto e intenta de nuevo.',
      401 || 403 =>
        'Google rechazó la búsqueda. Revisa la clave y las APIs habilitadas.',
      429 => 'Límite de búsquedas alcanzado. Intenta más tarde.',
      _ =>
        'La búsqueda no está disponible. Comprueba Internet e intenta nuevamente.',
    });
  }
}

/// Rutas peatonales con Routes API (`directions/v2:computeRoutes`).
class GoogleRoutesService implements RoutingService {
  GoogleRoutesService({String? apiKey, RoutingTransport? transport})
    : _apiKey = apiKey ?? GoogleMapsConfig.routesApiKey,
      _transport = transport ?? const HttpRoutingTransport();

  static final _uri = Uri.parse(
    'https://routes.googleapis.com/directions/v2:computeRoutes',
  );
  static const _fieldMask =
      'routes.distanceMeters,routes.duration,routes.polyline.encodedPolyline,'
      'routes.legs.steps.distanceMeters,routes.legs.steps.staticDuration,'
      'routes.legs.steps.startLocation,routes.legs.steps.endLocation,'
      'routes.legs.steps.navigationInstruction';

  final String _apiKey;
  final RoutingTransport _transport;

  @override
  bool get isConfigured => _apiKey.isNotEmpty;

  @override
  Future<NavigationRoute> walkingRoute({
    required GeoPoint origin,
    required NavigationDestination destination,
  }) async {
    if (!isConfigured) {
      throw const RoutingException(
        'Falta la clave de Google para rutas (secrets.json).',
      );
    }
    final RoutingTransportResponse response;
    try {
      response = await _transport.postJson(
        _uri,
        headers: {
          ...GoogleMapsConfig.headers(_apiKey),
          HttpHeaders.contentTypeHeader: 'application/json',
          'X-Goog-FieldMask': _fieldMask,
        },
        body: {
          'origin': _waypoint(origin),
          'destination': _waypoint(
            GeoPoint(destination.latitude, destination.longitude),
          ),
          'travelMode': 'WALK',
          'languageCode': 'es',
          'units': 'METRIC',
        },
      );
    } on TimeoutException {
      throw const RoutingException(
        'El proveedor de rutas tardó demasiado en responder.',
      );
    } on SocketException {
      throw const RoutingException('Sin conexión para calcular la ruta.');
    }
    if (response.statusCode != 200) {
      throw RoutingException(switch (response.statusCode) {
        400 => 'La solicitud de ruta fue rechazada por ser inválida.',
        401 || 403 =>
          'Google rechazó la ruta. Revisa que Routes API esté habilitada '
              'para la clave.',
        429 =>
          'El servicio de rutas alcanzó temporalmente su límite de '
              'solicitudes.',
        _ => 'El proveedor de rutas no está disponible temporalmente.',
      });
    }
    try {
      return decodeGoogleRoute(jsonDecode(response.body), destination);
    } on RoutingException {
      rethrow;
    } catch (error) {
      throw RoutingException('Respuesta de rutas inválida: $error');
    }
  }

  static Map<String, Object> _waypoint(GeoPoint point) => {
    'location': {
      'latLng': {'latitude': point.latitude, 'longitude': point.longitude},
    },
  };
}

/// Convierte la respuesta de Routes API al modelo de NAVI-EYES.
NavigationRoute decodeGoogleRoute(
  Object? value,
  NavigationDestination destination,
) {
  final root = value as Map<String, Object?>;
  final routes = root['routes'] as List<Object?>?;
  if (routes == null || routes.isEmpty) {
    throw const RoutingException(
      'No se encontró una ruta peatonal hasta el destino.',
    );
  }
  final route = routes.first as Map<String, Object?>;
  var geometry = <GeoPoint>[];
  try {
    final polyline = route['polyline'] as Map<String, Object?>;
    geometry = decodeEncodedPolyline(polyline['encodedPolyline'] as String);
    if (geometry.length < 2 || geometry.any((p) => !isValidGeoPoint(p))) {
      geometry = [];
    }
  } on Object {
    geometry = [];
  }
  final legs = (route['legs'] as List<Object?>?) ?? const [];
  final steps = <NavigationStep>[];
  for (final leg in legs) {
    final rawSteps =
        ((leg as Map<String, Object?>)['steps'] as List<Object?>?) ?? const [];
    for (final raw in rawSteps) {
      final step = raw as Map<String, Object?>;
      final instruction =
          step['navigationInstruction'] as Map<String, Object?>? ?? const {};
      steps.add(
        NavigationStep(
          instruction: _nonEmpty(instruction['instructions']) ?? 'Continúa.',
          maneuver:
              _nonEmpty(instruction['maneuver']) ?? 'MANEUVER_UNSPECIFIED',
          distanceMeters: ((step['distanceMeters'] as num?) ?? 0).toDouble(),
          duration: _googleDuration(step['staticDuration']),
          start: _latLng(step['startLocation']),
          end: _latLng(step['endLocation']),
        ),
      );
    }
  }
  final end = GeoPoint(destination.latitude, destination.longitude);
  final distance = ((route['distanceMeters'] as num?) ?? 0).toDouble();
  final duration = _googleDuration(route['duration']);
  if (steps.isEmpty) {
    // Destino muy cercano: Google puede omitir pasos.
    steps.add(
      NavigationStep(
        instruction: 'Continúa hacia ${destination.name}.',
        maneuver: 'STRAIGHT',
        distanceMeters: distance,
        duration: duration,
        start: geometry.isNotEmpty ? geometry.first : end,
        end: end,
      ),
    );
  }
  return NavigationRoute(
    destination: destination,
    distanceMeters: distance,
    duration: duration,
    geometry: geometry,
    steps: steps,
  );
}

String? _nonEmpty(Object? value) {
  final text = (value as String?)?.trim();
  return text == null || text.isEmpty ? null : text;
}

GeoPoint _latLng(Object? raw) {
  final latLng =
      (raw as Map<String, Object?>)['latLng'] as Map<String, Object?>;
  return GeoPoint(
    (latLng['latitude'] as num).toDouble(),
    (latLng['longitude'] as num).toDouble(),
  );
}

/// Routes API expresa duraciones como «123s» o «12.5s».
Duration _googleDuration(Object? raw) {
  if (raw == null) return Duration.zero;
  final text = raw as String;
  final seconds = double.parse(
    text.endsWith('s') ? text.substring(0, text.length - 1) : text,
  );
  if (!seconds.isFinite || seconds < 0) {
    throw const FormatException('Duración inválida.');
  }
  return Duration(milliseconds: (seconds * 1000).round());
}

/// Dirección aproximada de un punto (Geocoding API, búsqueda inversa), para
/// responder «¿dónde estoy?».
class GoogleReverseGeocoder {
  GoogleReverseGeocoder({String? apiKey, GoogleGet? get})
    : _apiKey = apiKey ?? GoogleMapsConfig.geocodingApiKey,
      _get = get ?? _httpGet;

  final String _apiKey;
  final GoogleGet _get;

  bool get isConfigured => _apiKey.isNotEmpty;

  /// `null` si Google no conoce una dirección para ese punto.
  Future<String?> addressAt(GeoPoint point) async {
    final uri = Uri.https('maps.googleapis.com', '/maps/api/geocode/json', {
      'latlng': '${point.latitude},${point.longitude}',
      'language': 'es',
      'key': _apiKey,
    });
    final response = await _get(
      uri,
      GoogleMapsConfig.headers(_apiKey),
    ).timeout(const Duration(seconds: 10));
    if (response.statusCode != 200) {
      throw HttpException('Geocoding respondió ${response.statusCode}.');
    }
    final root = jsonDecode(response.body) as Map<String, dynamic>;
    final status = root['status'] as String?;
    if (status == 'ZERO_RESULTS') return null;
    if (status != 'OK') throw FormatException('Estado $status.');
    final results = root['results'] as List<dynamic>;
    if (results.isEmpty) return null;
    final address =
        (results.first as Map<String, dynamic>)['formatted_address'] as String?;
    // El país sobra al decirlo en voz alta.
    return address?.replaceFirst(RegExp(r',\s*Colombia$'), '');
  }
}
