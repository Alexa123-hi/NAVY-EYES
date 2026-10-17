import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/models/location_observation.dart';
import 'package:navi_eyes/models/navigation_destination.dart';
import 'package:navi_eyes/models/navigation_features.dart';
import 'package:navi_eyes/models/navigation_observation.dart';
import 'package:navi_eyes/models/navigation_route.dart';
import 'package:navi_eyes/services/location/location_service.dart';
import 'package:navi_eyes/services/navigation/navigation_coordinator.dart';
import 'package:navi_eyes/services/navigation/navigation_math.dart';
import 'package:navi_eyes/services/navigation/routing_service.dart';

void main() {
  final now = DateTime.utc(2026, 10, 13, 12);

  group('LocationService', () {
    test(
      'solicita permiso cuando está denegado y devuelve ubicación válida',
      () async {
        final platform = _FakeLocationPlatform(
          permission: AppLocationPermission.denied,
          requestedPermission: AppLocationPermission.whileInUse,
          location: _rawLocation(now),
        );
        final service = LocationService(platform: platform, now: () => now);

        expect(await service.requestAccess(), LocationAccessStatus.ready);
        final location = await service.currentLocation();

        expect(platform.requestCount, 1);
        expect(location.available, isTrue);
        expect(location.latitude, 19.4326);
        expect(location.longitude, -99.1332);
        expect(location.accuracyMeters, 5);
        expect(location.speedMetersPerSecond, 1.25);
        expect(location.headingDegrees, 90);
        expect(location.timestamp, now);
        expect(location.isStale, isFalse);
      },
    );

    test(
      'no solicita ubicación en segundo plano y trata permiso permanente',
      () async {
        final platform = _FakeLocationPlatform(
          permission: AppLocationPermission.deniedForever,
        );
        final service = LocationService(platform: platform);

        expect(
          await service.requestAccess(),
          LocationAccessStatus.permissionDeniedForever,
        );
        expect(platform.requestCount, 0);
      },
    );

    test('detecta GPS desactivado antes de consultar permisos', () async {
      final platform = _FakeLocationPlatform(serviceEnabled: false);
      final service = LocationService(platform: platform);

      expect(
        await service.requestAccess(),
        LocationAccessStatus.servicesDisabled,
      );
      expect(platform.checkPermissionCount, 0);
      expect(platform.requestCount, 0);
    });

    test(
      'marca ubicación antigua como stale y filtra rumbo no fiable',
      () async {
        final platform = _FakeLocationPlatform(
          permission: AppLocationPermission.whileInUse,
          location: _rawLocation(
            now.subtract(const Duration(seconds: 20)),
            headingAccuracyDegrees: 90,
          ),
        );
        final service = LocationService(
          platform: platform,
          maximumAge: const Duration(seconds: 15),
          now: () => now,
        );

        final location = await service.currentLocation();

        expect(location.isStale, isTrue);
        expect(location.headingDegrees, isNull);
        expect(location.speedMetersPerSecond, 1.25);
      },
    );

    test('expone errores del proveedor en vez de ocultarlos', () async {
      final service = LocationService(
        platform: _FakeLocationPlatform(
          permission: AppLocationPermission.whileInUse,
          positionError: StateError('provider failed'),
        ),
      );

      await expectLater(
        service.currentLocation(),
        throwsA(
          isA<LocationServiceException>().having(
            (error) => error.status,
            'status',
            LocationAccessStatus.providerError,
          ),
        ),
      );
    });
  });

  group('modelos y matemáticas GPS', () {
    test('rechaza coordenadas inválidas de observación', () {
      expect(
        () => LocationObservation(
          latitude: 91,
          longitude: 0,
          accuracyMeters: 5,
          speedMetersPerSecond: null,
          headingDegrees: null,
          timestamp: now,
          available: true,
          isStale: false,
        ),
        throwsArgumentError,
      );
    });

    test('calcula distancia y bearing geográficos', () {
      const origin = GeoPoint(0, 0);
      const east = GeoPoint(0, 1);

      expect(geographicDistanceMeters(origin, east), closeTo(111195, 2));
      expect(bearingDegrees(origin, east), closeTo(90, 0.01));
    });

    test('calcula dirección relativa sin aceptar heading inválido', () {
      expect(
        relativeDirection(headingDegrees: 0, targetBearingDegrees: 90),
        RelativeDirection.right,
      );
      expect(
        relativeDirection(headingDegrees: 90, targetBearingDegrees: 0),
        RelativeDirection.left,
      );
      expect(
        relativeDirection(headingDegrees: null, targetBearingDegrees: 0),
        RelativeDirection.unknown,
      );
    });

    test('valida y normaliza destino', () {
      final destination = NavigationDestination(
        name: '  Biblioteca  ',
        latitude: 19.4,
        longitude: -99.1,
      );

      expect(destination.name, 'Biblioteca');
      expect(
        () => NavigationDestination(name: ' ', latitude: 0, longitude: 0),
        throwsArgumentError,
      );
      expect(
        () =>
            NavigationDestination(name: 'Invalid', latitude: 91, longitude: 0),
        throwsArgumentError,
      );
    });

    test('rechaza rutas con geometría o métricas inválidas', () {
      final destination = _destination();

      expect(
        () => NavigationRoute(
          destination: destination,
          distanceMeters: 10,
          duration: const Duration(seconds: -1),
          geometry: const [GeoPoint(0, 0), GeoPoint(0, 1)],
          steps: [_step(GeoPoint(0, 0), GeoPoint(0, 1))],
        ),
        throwsArgumentError,
      );
      expect(
        () => NavigationRoute(
          destination: destination,
          distanceMeters: 10,
          duration: const Duration(seconds: 10),
          geometry: const [GeoPoint(0, 0), GeoPoint(100, 1)],
          steps: [_step(GeoPoint(0, 0), GeoPoint(0, 1))],
        ),
        throwsArgumentError,
      );
    });

    test('NavigationFeatures conserva máscara para ceros y ausencias', () {
      final observation = NavigationObservation(
        gpsAvailable: true,
        gpsAccuracyMeters: 0,
        destinationConfigured: false,
        routeAvailable: false,
        distanceRemainingMeters: 0,
        durationRemaining: Duration.zero,
        nextManeuver: null,
        relativeDirection: RelativeDirection.straight,
        routeDeviationMeters: null,
        timestamp: now,
        state: NavigationServiceState.ready,
      );
      final features = NavigationFeatures.fromObservations(
        navigation: observation,
        location: null,
        now: now,
      );

      expect(features.values, hasLength(8));
      expect(features.values[1], 0);
      expect(features.values[4], 0);
      expect(features.mask, [1, 1, 1, 1, 1, 1, 0, 0]);
    });
  });

  group('proveedor de rutas', () {
    test('FakeRoutingService funciona sin Internet ni credenciales', () async {
      final service = FakeRoutingService();
      final route = await service.walkingRoute(
        origin: const GeoPoint(0, 0),
        destination: _destination(),
      );

      expect(service.isConfigured, isTrue);
      expect(service.requestCount, 1);
      expect(route.geometry, hasLength(2));
      expect(route.steps.single.instruction, 'Continúa hacia Destino.');
      expect(route.distanceMeters, greaterThan(0));
    });

    test(
      'ProxyRoutingService queda NOT CONFIGURED sin endpoint y no hace llamadas',
      () async {
        final transport = _FakeRoutingTransport();
        final service = ProxyRoutingService(transport: transport);

        expect(service.isConfigured, isFalse);
        await expectLater(
          service.walkingRoute(
            origin: const GeoPoint(0, 0),
            destination: _destination(),
          ),
          throwsA(isA<RoutingException>()),
        );
        expect(transport.requestCount, 0);
        expect(
          createDefaultRoutingService(proxyEndpoint: ''),
          isA<ProxyRoutingService>(),
        );
        expect(
          createDefaultRoutingService(
            proxyEndpoint: 'https://proxy.example.test/routes',
          ),
          isA<ProxyRoutingService>(),
        );
      },
    );

    test(
      'proxy configurable decodifica ruta sin llamadas de red reales',
      () async {
        final transport = _FakeRoutingTransport(
          response: const RoutingTransportResponse(
            200,
            '{"distanceMeters":1000,"durationSeconds":600,'
            '"polyline":"????","steps":[{"distanceMeters":1000,'
            '"durationSeconds":600,'
            '"startLocation":{"latitude":0,"longitude":0},'
            '"endLocation":{"latitude":0,"longitude":1},'
            '"instruction":"Gira a la derecha",'
            '"maneuver":"TURN_RIGHT"}]}',
          ),
        );
        final service = ProxyRoutingService(
          proxyEndpoint: Uri.parse('https://proxy.example.test/routes'),
          transport: transport,
        );

        final route = await service.walkingRoute(
          origin: const GeoPoint(0, 0),
          destination: _destination(),
        );

        expect(service.isConfigured, isTrue);
        expect(transport.requestCount, 1);
        expect(transport.lastUri!.host, 'proxy.example.test');
        expect(transport.lastHeaders, {
          HttpHeaders.contentTypeHeader: 'application/json',
        });
        expect(transport.lastBody, {
          'origin': {'latitude': 0.0, 'longitude': 0.0},
          'destination': {'latitude': 19.4326, 'longitude': -99.12},
          'travelMode': 'WALK',
        });
        expect(route.geometry, hasLength(2));
        expect(route.steps.single.instruction, 'Gira a la derecha');
        expect(route.steps.single.maneuver, 'TURN_RIGHT');
      },
    );

    test('decodifica geometría encoded-polyline estándar usada por ORS', () {
      final geometry = decodeEncodedPolyline('_p~iF~ps|U_ulLnnqC_mqNvxq`@');

      expect(geometry, hasLength(3));
      expect(geometry[0].latitude, closeTo(38.5, 1e-6));
      expect(geometry[0].longitude, closeTo(-120.2, 1e-6));
      expect(geometry[1].latitude, closeTo(40.7, 1e-6));
      expect(geometry[1].longitude, closeTo(-120.95, 1e-6));
      expect(geometry[2].latitude, closeTo(43.252, 1e-6));
      expect(geometry[2].longitude, closeTo(-126.453, 1e-6));
    });

    test('error HTTP del proxy se propaga', () async {
      final transport = _FakeRoutingTransport(
        response: const RoutingTransportResponse(
          502,
          '{"error":{"code":"routing_provider_error",'
          '"message":"detalle sensible"}}',
        ),
      );
      final service = ProxyRoutingService(
        proxyEndpoint: Uri.parse('https://proxy.example.test/routes'),
        transport: transport,
      );

      await expectLater(
        service.walkingRoute(
          origin: const GeoPoint(0, 0),
          destination: _destination(),
        ),
        throwsA(
          isA<RoutingException>()
              .having(
                (error) => error.message,
                'message',
                contains('no está disponible'),
              )
              .having(
                (error) => error.message,
                'internal detail',
                isNot(contains('sensible')),
              ),
        ),
      );
      expect(transport.requestCount, 1);
      expect(service, isA<ProxyRoutingService>());
    });

    test('rechaza endpoint proxy sin HTTPS', () {
      expect(
        () => createDefaultRoutingService(
          proxyEndpoint: 'http://proxy.example.test/routes',
        ),
        throwsArgumentError,
      );
    });
  });

  group('NavigationCoordinator', () {
    test(
      'solicita ruta, actualiza próxima maniobra e inicia/detiene',
      () async {
        final platform = _FakeLocationPlatform(
          permission: AppLocationPermission.whileInUse,
          location: _rawLocation(now),
        );
        addTearDown(platform.dispose);
        final routeService = FakeRoutingService();
        final coordinator = NavigationCoordinator(
          locationService: LocationService(platform: platform, now: () => now),
          routingService: routeService,
          now: () => now,
        );
        addTearDown(coordinator.dispose);
        coordinator.setDestination(_destination());

        await coordinator.requestRoute();

        expect(coordinator.route, isNotNull);
        expect(coordinator.observation.routeAvailable, isTrue);
        expect(coordinator.observation.nextManeuver, contains('Continúa'));
        expect(
          coordinator.observation.nextManeuverDistanceMeters,
          greaterThan(0),
        );
        expect(coordinator.observation.distanceRemainingMeters, greaterThan(0));
        expect(
          coordinator.observation.state,
          NavigationServiceState.routeReady,
        );

        await coordinator.startNavigation();
        expect(coordinator.isNavigating, isTrue);
        await coordinator.stopNavigation();
        expect(coordinator.isNavigating, isFalse);
        expect(coordinator.observation.state, NavigationServiceState.stopped);
      },
    );

    test('bloquea precisión insuficiente y ubicaciones stale', () async {
      final platform = _FakeLocationPlatform(
        permission: AppLocationPermission.whileInUse,
        location: _rawLocation(now, accuracyMeters: 80),
      );
      final coordinator = NavigationCoordinator(
        locationService: LocationService(platform: platform, now: () => now),
        routingService: FakeRoutingService(),
        now: () => now,
      );
      addTearDown(coordinator.dispose);
      coordinator.setDestination(_destination());
      await coordinator.requestRoute();
      expect(
        coordinator.observation.state,
        NavigationServiceState.locationUnavailable,
      );
      expect(coordinator.route, isNull);

      platform.location = _rawLocation(
        now.subtract(const Duration(minutes: 1)),
        accuracyMeters: 5,
      );
      await coordinator.requestRoute();
      expect(coordinator.observation.message, contains('antigua'));
      expect(coordinator.route, isNull);
    });

    test('reporta GPS desactivado y error del proveedor', () async {
      final disabledCoordinator = NavigationCoordinator(
        locationService: LocationService(
          platform: _FakeLocationPlatform(serviceEnabled: false),
        ),
      );
      addTearDown(disabledCoordinator.dispose);
      await disabledCoordinator.refreshLocation();
      expect(
        disabledCoordinator.observation.state,
        NavigationServiceState.locationServicesDisabled,
      );

      final errorCoordinator = NavigationCoordinator(
        locationService: LocationService(
          platform: _FakeLocationPlatform(
            permission: AppLocationPermission.whileInUse,
            positionError: StateError('GPS failure'),
          ),
        ),
      );
      addTearDown(errorCoordinator.dispose);
      await errorCoordinator.refreshLocation();
      expect(
        errorCoordinator.observation.state,
        NavigationServiceState.locationUnavailable,
      );
      expect(errorCoordinator.observation.message, contains('GPS failure'));
    });

    test('controla recálculo por desviación e intervalo mínimo', () async {
      var clock = now;
      final platform = _FakeLocationPlatform(
        permission: AppLocationPermission.whileInUse,
        location: _rawLocation(now),
      );
      addTearDown(platform.dispose);
      final routing = FakeRoutingService();
      final coordinator = NavigationCoordinator(
        locationService: LocationService(platform: platform, now: () => clock),
        routingService: routing,
        now: () => clock,
      );
      addTearDown(coordinator.dispose);
      coordinator.setDestination(_destination(longitude: 0.01));
      await coordinator.requestRoute();
      await coordinator.startNavigation();
      await _flushStream();

      platform.positions.add(
        _rawLocation(clock, latitude: 0.001, longitude: 0.005),
      );
      await _flushStream();
      expect(coordinator.observation.message, contains('desviación'));
      expect(routing.requestCount, 1);

      clock = clock.add(const Duration(seconds: 61));
      platform.positions.add(
        _rawLocation(clock, latitude: 0.001, longitude: 0.005),
      );
      await _flushStream();
      expect(routing.requestCount, 2);
      await coordinator.stopNavigation();
    });

    test('un recálculo fallido también respeta el intervalo mínimo', () async {
      var clock = now;
      final platform = _FakeLocationPlatform(
        permission: AppLocationPermission.whileInUse,
        location: _rawLocation(now),
      );
      addTearDown(platform.dispose);
      final routing = _FailingRecalculationRoutingService();
      final coordinator = NavigationCoordinator(
        locationService: LocationService(platform: platform, now: () => clock),
        routingService: routing,
        now: () => clock,
      );
      addTearDown(coordinator.dispose);
      coordinator.setDestination(_destination(longitude: -99.12));
      await coordinator.requestRoute();
      await coordinator.startNavigation();
      await _flushStream();

      clock = clock.add(const Duration(seconds: 61));
      platform.positions.add(
        _rawLocation(clock, latitude: 19.4426, longitude: -99.1266),
      );
      await _flushStream();
      expect(routing.requestCount, 2);
      expect(coordinator.observation.message, contains('recalcular'));

      clock = clock.add(const Duration(seconds: 1));
      platform.positions.add(
        _rawLocation(clock, latitude: 19.4427, longitude: -99.1266),
      );
      await _flushStream();
      expect(routing.requestCount, 2);
      await coordinator.stopNavigation();
    });

    test('una ruta de proveedor real no se etiqueta como simulada', () async {
      final coordinator = NavigationCoordinator(
        locationService: LocationService(
          platform: _FakeLocationPlatform(
            permission: AppLocationPermission.whileInUse,
            location: _rawLocation(now),
          ),
          now: () => now,
        ),
        routingService: ProxyRoutingService(
          proxyEndpoint: Uri.parse('https://proxy.example.test/routes'),
          transport: _FakeRoutingTransport(
            response: const RoutingTransportResponse(
              200,
              '{"distanceMeters":1000,"durationSeconds":600,'
              '"polyline":"????","steps":[{"distanceMeters":1000,'
              '"durationSeconds":600,'
              '"startLocation":{"latitude":19.4326,'
              '"longitude":-99.1332},'
              '"endLocation":{"latitude":19.4326,'
              '"longitude":-99.12},'
              '"instruction":"Continúa","maneuver":"STRAIGHT"}]}',
            ),
          ),
        ),
        now: () => now,
      );
      addTearDown(coordinator.dispose);
      coordinator.setDestination(_destination());

      await coordinator.requestRoute();

      expect(coordinator.usesSimulatedRoutes, isFalse);
      expect(coordinator.observation.message, isNot(contains('simulada')));
    });

    test('FakeRoutingService expone fallos de proveedor', () async {
      final coordinator = NavigationCoordinator(
        locationService: LocationService(
          platform: _FakeLocationPlatform(
            permission: AppLocationPermission.whileInUse,
            location: _rawLocation(now),
          ),
          now: () => now,
        ),
        routingService: FakeRoutingService(failure: StateError('route failed')),
        now: () => now,
      );
      addTearDown(coordinator.dispose);
      coordinator.setDestination(_destination());

      await coordinator.requestRoute();

      expect(
        coordinator.observation.state,
        NavigationServiceState.routeUnavailable,
      );
      expect(coordinator.observation.message, contains('route failed'));
    });

    test('mantiene separado el vector de YOLO/Depth/SegFormer', () {
      final coordinator = NavigationCoordinator(now: () => now);
      addTearDown(coordinator.dispose);

      expect(coordinator.features.values, hasLength(8));
      expect(coordinator.features.mask, hasLength(8));
      expect(coordinator.proxyRoutingConfigured, isFalse);
      expect(
        coordinator.routingProviderDescription,
        contains('NOT CONFIGURED'),
      );
    });
  });
}

NavigationDestination _destination({double longitude = -99.12}) =>
    NavigationDestination(
      name: 'Destino',
      latitude: 19.4326,
      longitude: longitude,
    );

NavigationStep _step(GeoPoint start, GeoPoint end) => NavigationStep(
  instruction: 'Continúa.',
  maneuver: 'STRAIGHT',
  distanceMeters: 10,
  duration: const Duration(seconds: 10),
  start: start,
  end: end,
);

RawLocation _rawLocation(
  DateTime timestamp, {
  double latitude = 19.4326,
  double longitude = -99.1332,
  double accuracyMeters = 5,
  double headingAccuracyDegrees = 5,
}) => RawLocation(
  latitude: latitude,
  longitude: longitude,
  accuracyMeters: accuracyMeters,
  speedMetersPerSecond: 1.25,
  headingDegrees: 90,
  headingAccuracyDegrees: headingAccuracyDegrees,
  timestamp: timestamp,
);

Future<void> _flushStream() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}

class _FakeLocationPlatform implements LocationPlatform {
  _FakeLocationPlatform({
    this.serviceEnabled = true,
    this.permission = AppLocationPermission.denied,
    this.requestedPermission = AppLocationPermission.denied,
    this.location,
    this.positionError,
  });

  bool serviceEnabled;
  AppLocationPermission permission;
  AppLocationPermission requestedPermission;
  RawLocation? location;
  Object? positionError;
  int checkPermissionCount = 0;
  int requestCount = 0;
  final positions = StreamController<RawLocation>.broadcast();

  @override
  Future<bool> isServiceEnabled() async => serviceEnabled;

  @override
  Future<AppLocationPermission> checkPermission() async {
    checkPermissionCount++;
    return permission;
  }

  @override
  Future<AppLocationPermission> requestPermission() async {
    requestCount++;
    permission = requestedPermission;
    return permission;
  }

  @override
  Future<RawLocation> currentPosition() async {
    if (positionError case final error?) throw error;
    final value = location;
    if (value == null) throw StateError('no location fixture');
    return value;
  }

  @override
  Stream<RawLocation> positionStream() => positions.stream;

  Future<void> dispose() => positions.close();
}

class _FakeRoutingTransport implements RoutingTransport {
  _FakeRoutingTransport({
    this.response = const RoutingTransportResponse(500, 'not configured'),
  });

  final RoutingTransportResponse response;
  int requestCount = 0;
  Uri? lastUri;
  Map<String, String>? lastHeaders;
  Map<String, Object?>? lastBody;

  @override
  Future<RoutingTransportResponse> postJson(
    Uri uri, {
    required Map<String, String> headers,
    required Map<String, Object?> body,
  }) async {
    requestCount++;
    lastUri = uri;
    lastHeaders = headers;
    lastBody = body;
    return response;
  }
}

class _FailingRecalculationRoutingService implements RoutingService {
  int requestCount = 0;

  @override
  bool get isConfigured => true;

  @override
  Future<NavigationRoute> walkingRoute({
    required GeoPoint origin,
    required NavigationDestination destination,
  }) async {
    requestCount++;
    if (requestCount > 1) throw StateError('recalculation failed');
    final distance = geographicDistanceMeters(
      origin,
      GeoPoint(destination.latitude, destination.longitude),
    );
    return NavigationRoute(
      destination: destination,
      distanceMeters: distance,
      duration: const Duration(minutes: 10),
      geometry: [origin, GeoPoint(destination.latitude, destination.longitude)],
      steps: [
        NavigationStep(
          instruction: 'Continúa.',
          maneuver: 'STRAIGHT',
          distanceMeters: distance,
          duration: const Duration(minutes: 10),
          start: origin,
          end: GeoPoint(destination.latitude, destination.longitude),
        ),
      ],
    );
  }
}
