import 'dart:convert';
import 'dart:io';

import '../../config/google_maps_config.dart';
import '../../models/navigation_destination.dart';
import '../../models/navigation_route.dart';
import 'google_maps_services.dart';
import 'navigation_math.dart';

abstract interface class RoutingService {
  bool get isConfigured;
  Future<NavigationRoute> walkingRoute({
    required GeoPoint origin,
    required NavigationDestination destination,
  });
}

/// Google Routes si hay clave en `secrets.json`; si no, el proxy propio.
RoutingService createDefaultRoutingService({
  String proxyEndpoint = const String.fromEnvironment('NAVI_EYES_ROUTES_PROXY'),
}) {
  if (GoogleMapsConfig.routesConfigured) return GoogleRoutesService();
  if (proxyEndpoint.isEmpty) return ProxyRoutingService();
  final endpoint = Uri.tryParse(proxyEndpoint);
  if (endpoint == null ||
      !endpoint.hasAuthority ||
      endpoint.scheme != 'https') {
    throw ArgumentError.value(
      proxyEndpoint,
      'proxyEndpoint',
      'El proxy debe ser una URL HTTPS válida.',
    );
  }
  return ProxyRoutingService(proxyEndpoint: endpoint);
}

class RoutingException implements Exception {
  const RoutingException(this.message);
  final String message;
  @override
  String toString() => message;
}

class FakeRoutingService implements RoutingService {
  FakeRoutingService({this.failure, this.onRequest});

  final Object? failure;
  final void Function()? onRequest;
  int requestCount = 0;

  @override
  bool get isConfigured => true;

  @override
  Future<NavigationRoute> walkingRoute({
    required GeoPoint origin,
    required NavigationDestination destination,
  }) async {
    requestCount++;
    onRequest?.call();
    if (failure != null) throw failure!;
    final end = GeoPoint(destination.latitude, destination.longitude);
    final distance = geographicDistanceMeters(origin, end);
    final duration = Duration(seconds: (distance / 1.2).round());
    return NavigationRoute(
      destination: destination,
      distanceMeters: distance,
      duration: duration,
      geometry: [origin, end],
      steps: [
        NavigationStep(
          instruction: 'Continúa hacia ${destination.name}.',
          maneuver: 'STRAIGHT',
          distanceMeters: distance,
          duration: duration,
          start: origin,
          end: end,
        ),
      ],
    );
  }
}

abstract interface class RoutingTransport {
  Future<RoutingTransportResponse> postJson(
    Uri uri, {
    required Map<String, String> headers,
    required Map<String, Object?> body,
  });
}

class RoutingTransportResponse {
  const RoutingTransportResponse(this.statusCode, this.body);
  final int statusCode;
  final String body;
}

class HttpRoutingTransport implements RoutingTransport {
  const HttpRoutingTransport();

  static const timeout = Duration(seconds: 15);

  @override
  Future<RoutingTransportResponse> postJson(
    Uri uri, {
    required Map<String, String> headers,
    required Map<String, Object?> body,
  }) async {
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final request = await client.postUrl(uri).timeout(timeout);
      headers.forEach(request.headers.set);
      // Bytes UTF-8 explícitos: `write` usa Latin-1 si el Content-Type no
      // declara charset, y Google recibía las tildes dañadas («ubicación»
      // llegaba inválida: la voz la pronunciaba mal y la búsqueda fallaba).
      final bytes = utf8.encode(jsonEncode(body));
      request.headers.contentLength = bytes.length;
      request.add(bytes);
      final response = await request.close().timeout(timeout);
      return RoutingTransportResponse(
        response.statusCode,
        await response.transform(utf8.decoder).join().timeout(timeout),
      );
    } finally {
      client.close(force: true);
    }
  }
}

/// Adaptador agnóstico para el contrato HTTPS controlado por NAVI-EYES.
/// El cliente nunca recibe ni almacena la credencial del proveedor de rutas.
class ProxyRoutingService implements RoutingService {
  ProxyRoutingService({Uri? proxyEndpoint, RoutingTransport? transport})
    : _proxyEndpoint = _validateProxyEndpoint(proxyEndpoint),
      _transport = transport ?? const HttpRoutingTransport();

  final Uri? _proxyEndpoint;
  final RoutingTransport _transport;

  @override
  bool get isConfigured => _proxyEndpoint != null;

  @override
  Future<NavigationRoute> walkingRoute({
    required GeoPoint origin,
    required NavigationDestination destination,
  }) async {
    final endpoint = _proxyEndpoint;
    if (endpoint == null) {
      throw const RoutingException(
        'El proxy de rutas no está configurado: falta el endpoint HTTPS.',
      );
    }
    final response = await _transport.postJson(
      endpoint,
      headers: const {HttpHeaders.contentTypeHeader: 'application/json'},
      body: {
        'origin': _point(origin),
        'destination': _point(
          GeoPoint(destination.latitude, destination.longitude),
        ),
        'travelMode': 'WALK',
      },
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw RoutingException(_proxyError(response.statusCode, response.body));
    }
    try {
      return _decodeProxyRoute(jsonDecode(response.body), destination);
    } catch (error) {
      if (error is RoutingException) rethrow;
      throw RoutingException('Respuesta de rutas inválida: $error');
    }
  }

  static Map<String, Object> _point(GeoPoint point) => {
    'latitude': point.latitude,
    'longitude': point.longitude,
  };
}

NavigationRoute _decodeProxyRoute(
  Object? value,
  NavigationDestination destination,
) {
  final root = value as Map<String, Object?>;
  // Preserve independently valid metrics/instructions if geometry is missing.
  var geometry = <GeoPoint>[];
  try {
    geometry = decodeEncodedPolyline(root['polyline'] as String);
    if (geometry.length < 2 || geometry.any((p) => !isValidGeoPoint(p))) {
      geometry = [];
    }
  } on Object {
    geometry = [];
  }
  final rawSteps = root['steps'] as List<Object?>;
  final steps = rawSteps
      .map((raw) {
        final step = raw as Map<String, Object?>;
        return NavigationStep(
          instruction: step['instruction'] as String? ?? 'Continúa.',
          maneuver: step['maneuver'] as String? ?? 'MANEUVER_UNSPECIFIED',
          distanceMeters: (step['distanceMeters'] as num).toDouble(),
          duration: _secondsDuration(step['durationSeconds']),
          start: _location(step['startLocation']),
          end: _location(step['endLocation']),
        );
      })
      .toList(growable: false);
  return NavigationRoute(
    destination: destination,
    distanceMeters: (root['distanceMeters'] as num).toDouble(),
    duration: _secondsDuration(root['durationSeconds']),
    geometry: geometry,
    steps: steps,
  );
}

GeoPoint _location(Object? raw) {
  final location = raw as Map<String, Object?>;
  return GeoPoint(
    (location['latitude'] as num).toDouble(),
    (location['longitude'] as num).toDouble(),
  );
}

Duration _secondsDuration(Object? raw) {
  final seconds = (raw as num).toDouble();
  if (!seconds.isFinite || seconds < 0) {
    throw const FormatException('Duración inválida.');
  }
  return Duration(milliseconds: (seconds * 1000).round());
}

String _proxyError(int statusCode, String body) {
  String? code;
  try {
    final decoded = jsonDecode(body) as Map<String, Object?>;
    final error = decoded['error'] as Map<String, Object?>?;
    code = error?['code'] as String?;
  } on Object {
    // El cuerpo del proxy no se refleja para no exponer detalles internos.
  }
  return switch ((statusCode, code)) {
    (400 || 413, _) || (_, 'invalid_request') =>
      'La solicitud de ruta fue rechazada por ser inválida.',
    (401 || 403, _) ||
    (_, 'unauthorized') ||
    (_, 'forbidden') => 'El proxy de rutas rechazó la autorización.',
    (429, _) || (_, 'rate_limited') =>
      'El servicio de rutas alcanzó temporalmente su límite de solicitudes.',
    (504, _) || (_, 'routing_timeout') =>
      'El proveedor de rutas tardó demasiado en responder.',
    (502, _) || (_, 'routing_provider_error') =>
      'El proveedor de rutas no está disponible temporalmente.',
    _ => 'El proxy de rutas no está disponible temporalmente.',
  };
}

List<GeoPoint> decodeEncodedPolyline(String encoded) {
  final result = <GeoPoint>[];
  var index = 0;
  var latitude = 0;
  var longitude = 0;
  int decodeValue() {
    var shift = 0;
    var value = 0;
    while (true) {
      if (index >= encoded.length) {
        throw const FormatException('Polyline truncado.');
      }
      final byte = encoded.codeUnitAt(index++) - 63;
      if (byte < 0 || byte > 63 || shift > 60) {
        throw const FormatException('Polyline inválido.');
      }
      value |= (byte & 0x1f) << shift;
      shift += 5;
      if (byte < 0x20) break;
    }
    return (value & 1) != 0 ? ~(value >> 1) : value >> 1;
  }

  while (index < encoded.length) {
    latitude += decodeValue();
    longitude += decodeValue();
    result.add(GeoPoint(latitude / 1e5, longitude / 1e5));
  }
  return result;
}

Uri? _validateProxyEndpoint(Uri? endpoint) {
  if (endpoint == null) return null;
  if (!endpoint.hasAuthority || endpoint.scheme != 'https') {
    throw ArgumentError.value(
      endpoint,
      'proxyEndpoint',
      'El proxy debe ser una URL HTTPS válida.',
    );
  }
  return endpoint;
}
