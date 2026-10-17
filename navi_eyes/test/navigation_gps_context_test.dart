import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/models/location_observation.dart';
import 'package:navi_eyes/models/place_search_result.dart';
import 'package:navi_eyes/screens/navigation_screen.dart';
import 'package:navi_eyes/services/location/location_service.dart';
import 'package:navi_eyes/services/location/location_service_activator.dart';
import 'package:navi_eyes/services/location/location_settings_service.dart';
import 'package:navi_eyes/services/navigation/navigation_coordinator.dart';
import 'package:navi_eyes/services/navigation/place_search_service.dart';
import 'package:navi_eyes/services/navigation/routing_service.dart';

void main() {
  testWidgets(
    'a los 30 s el servicio real serializa location en JSON del proxy',
    (tester) async {
      var clock = DateTime.utc(2026, 10, 14, 12);
      final platform = _Platform(now: () => clock);
      final coordinator = NavigationCoordinator(
        locationService: LocationService(platform: platform, now: () => clock),
        now: () => clock,
      );
      final transport = _SearchTransport();
      final search = ProxyPlaceSearchService(
        endpoint: Uri.parse('https://proxy.example.test/v1/places:search'),
        transport: transport,
      );
      addTearDown(coordinator.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: NavigationScreen(
            coordinator: coordinator,
            searchService: search,
            now: () => clock,
            locationSettings: _Settings(),
            mapBuilder: (_) => const SizedBox(),
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('location-action')));
      await tester.pumpAndSettle();
      clock = clock.add(const Duration(seconds: 30));
      for (final query in ['centro comercial', 'centro comercial Bogotá']) {
        await tester.enterText(find.byType(TextField).first, query);
        await tester.tap(find.text('Buscar destino'));
        await tester.pumpAndSettle();
        expect(transport.body, {
          'text': query,
          'location': {'latitude': 4.15, 'longitude': -73.63},
        });
      }
      expect(transport.calls, 2);
      expect(platform.reads, 1);
      expect(platform.streams, 0);
    },
  );
  for (final delay in [0, 20, 30, 300, 301]) {
    for (final query in ['centro comercial', 'centro comercial Bogotá']) {
      testWidgets('GPS comprobado, búsqueda a los $delay s: $query', (
        tester,
      ) async {
        var clock = DateTime.utc(2026, 10, 14, 12);
        final platform = _Platform(now: () => clock);
        final coordinator = NavigationCoordinator(
          locationService: LocationService(
            platform: platform,
            now: () => clock,
          ),
          now: () => clock,
        );
        final search = _Search();
        addTearDown(coordinator.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: NavigationScreen(
              coordinator: coordinator,
              searchService: search,
              now: () => clock,
              locationSettings: _Settings(),
              mapBuilder: (_) => const SizedBox(),
            ),
          ),
        );
        await tester.tap(find.byKey(const ValueKey('location-action')));
        await tester.pumpAndSettle();
        expect(find.text('Ubicación disponible.'), findsOneWidget);
        clock = clock.add(Duration(seconds: delay));
        await tester.enterText(find.byType(TextField).first, query);
        await tester.tap(find.text('Buscar destino'));
        await tester.pumpAndSettle();
        expect(search.query, query);
        if (delay <= searchContextMaximumAge.inSeconds) {
          expect(search.location!.latitude, 4.15);
          expect(search.location!.longitude, -73.63);
        } else {
          expect(search.location, isNull);
          expect(find.text('Ubicación desactualizada'), findsOneWidget);
        }
        expect(
          platform.reads,
          1,
        ); // No silent refresh or persistent GPS stream.
        expect(platform.streams, 0);
        expect(defaultLocationMaximumAge, const Duration(seconds: 15));
      });
    }
  }
  test(
    'búsqueda separa stale operativo de su propia edad y mantiene precisión',
    () {
      final now = DateTime.utc(2026, 10, 14, 12);
      LocationObservation sample({double accuracy = 5, int age = 30}) =>
          LocationObservation(
            latitude: 4.15,
            longitude: -73.63,
            accuracyMeters: accuracy,
            speedMetersPerSecond: null,
            headingDegrees: null,
            timestamp: now.subtract(Duration(seconds: age)),
            available: true,
            isStale: true,
          );
      PlaceSearchLocation? context(LocationObservation value) =>
          PlaceSearchLocation.fromObservation(
            value,
            now: now,
            maximumAge: searchContextMaximumAge,
            maximumAccuracyMeters: 40,
            rejectOperationalStaleness: false,
          );
      expect(context(sample()), isNotNull);
      expect(context(sample(accuracy: 41)), isNull);
      expect(context(sample(age: 301)), isNull);
      expect(
        PlaceSearchLocation.fromObservation(
          sample(),
          now: now,
          maximumAge: defaultLocationMaximumAge,
          maximumAccuracyMeters: 40,
        ),
        isNull,
      );
    },
  );
  test(
    'contexto omite GPS ausente, antiguo o impreciso con mismos umbrales',
    () {
      final now = DateTime.now();
      PlaceSearchLocation? context(LocationObservation? value) =>
          PlaceSearchLocation.fromObservation(
            value,
            now: now,
            maximumAge: defaultLocationMaximumAge,
            maximumAccuracyMeters: defaultMaximumNavigationAccuracy,
          );
      LocationObservation observation({
        double accuracy = 5,
        int age = 0,
        bool stale = false,
      }) => LocationObservation(
        latitude: 4.15,
        longitude: -73.63,
        accuracyMeters: accuracy,
        speedMetersPerSecond: null,
        headingDegrees: null,
        timestamp: now.subtract(Duration(seconds: age)),
        available: true,
        isStale: stale,
      );
      expect(context(null), isNull);
      expect(context(LocationObservation.unavailable(timestamp: now)), isNull);
      expect(context(observation(age: 16)), isNull);
      expect(context(observation(stale: true)), isNull);
      expect(context(observation(accuracy: 41)), isNull);
      expect(context(observation(accuracy: 40, age: 15))!.latitude, 4.15);
    },
  );
  for (final kind in [
    'disabled',
    'disabledDeclined',
    'disabledNoPermission',
    'denied',
    'permanent',
    'valid',
  ]) {
    testWidgets(
      'Activar ubicación: $kind, sin stream adicional; Ajustes solo fallback',
      (tester) async {
        final platform = _Platform(
          enabled: !kind.startsWith('disabled'),
          permission: kind == 'denied'
              ? AppLocationPermission.denied
              : kind == 'permanent'
              ? AppLocationPermission.deniedForever
              : AppLocationPermission.whileInUse,
        );
        final settings = _Settings();
        final activator = _Activator(
          platform,
          outcome: switch (kind) {
            'disabledDeclined' => LocationServiceActivation.notEnabled,
            'disabledNoPermission' =>
              LocationServiceActivation.permissionDenied,
            _ => LocationServiceActivation.enabled,
          },
        );
        final coordinator = NavigationCoordinator(
          locationService: LocationService(platform: platform),
          routingService: FakeRoutingService(),
        );
        final search = _Search();
        addTearDown(coordinator.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: NavigationScreen(
              coordinator: coordinator,
              searchService: search,
              locationSettings: settings,
              locationActivator: activator,
              mapBuilder: (_) => const SizedBox(),
            ),
          ),
        );
        expect(find.text('Activar ubicación'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('location-action')));
        await tester.pumpAndSettle();
        // El servicio solo se solicita con el diálogo oficial cuando está
        // apagado; Ajustes nunca se abre automáticamente.
        expect(activator.calls, kind.startsWith('disabled') ? 1 : 0);
        expect(settings.locationCalls + settings.appCalls, 0);
        if (kind == 'disabled') {
          // Diálogo oficial aceptado: vuelve solo al flujo normal.
          expect(find.text('Ubicación disponible.'), findsOneWidget);
          expect(platform.permissionChecks, 1);
          expect(find.text('Abrir ajustes de ubicación'), findsNothing);
        } else if (kind == 'disabledDeclined') {
          expect(find.text('La ubicación sigue desactivada'), findsOneWidget);
          expect(find.text('Activar ubicación'), findsOneWidget);
          // Fallback explícito, nunca automático.
          await tester.ensureVisible(find.text('Abrir ajustes de ubicación'));
          await tester.tap(find.text('Abrir ajustes de ubicación'));
          await tester.pumpAndSettle();
          expect(settings.locationCalls, 1);
          expect(platform.permissionChecks, 0);
        } else if (kind == 'disabledNoPermission') {
          expect(find.text('Permiso de ubicación necesario'), findsOneWidget);
          expect(find.text('Intentar de nuevo'), findsOneWidget);
          expect(find.text('Abrir ajustes de la aplicación'), findsNothing);
        } else if (kind == 'permanent') {
          expect(
            find.textContaining('denegado permanentemente'),
            findsOneWidget,
          );
          await tester.tap(find.text('Abrir ajustes de la aplicación'));
          await tester.pumpAndSettle();
          expect(settings.appCalls, 1);
          expect(platform.requests, 0);
        } else if (kind == 'denied') {
          expect(platform.requests, 1);
          expect(
            find.textContaining(
              'NAVI-EYES necesita acceso a tu ubicación para calcular rutas',
            ),
            findsOneWidget,
          );
          expect(find.text('Intentar de nuevo'), findsOneWidget);
          // Un rechazo normal no envía a Ajustes.
          expect(find.text('Abrir ajustes de la aplicación'), findsNothing);
          expect(find.text('Abrir ajustes de ubicación'), findsNothing);
        } else {
          expect(find.text('Ubicación disponible.'), findsOneWidget);
          expect(find.textContaining('Latitud:'), findsNothing);
        }
        await tester.enterText(
          find.byType(TextField).first,
          'centro comercial Bogotá',
        );
        await tester.tap(find.text('Buscar destino'));
        await tester.pumpAndSettle();
        expect(search.query, 'centro comercial Bogotá');
        if (kind == 'valid' || kind == 'disabled') {
          expect(search.location!.latitude, 4.15);
          expect(search.location!.longitude, -73.63);
        } else {
          expect(search.location, isNull);
          expect(platform.reads, 0);
        }
        expect(platform.streams, 0);
      },
    );
  }
  testWidgets(
    'permiso inicialmente denegado puede concederse con flujo existente',
    (tester) async {
      final platform = _Platform(
        permission: AppLocationPermission.denied,
        grantOnRequest: true,
      );
      final coordinator = NavigationCoordinator(
        locationService: LocationService(platform: platform),
      );
      addTearDown(coordinator.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: NavigationScreen(
            coordinator: coordinator,
            locationSettings: _Settings(),
            mapBuilder: (_) => const SizedBox(),
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('location-action')));
      await tester.pumpAndSettle();
      expect(platform.requests, 1);
      expect(platform.reads, 1);
      expect(platform.streams, 0);
      expect(find.text('Ubicación disponible.'), findsOneWidget);
    },
  );
  testWidgets(
    'Android conserva denegación permanente devuelta por requestPermission',
    (tester) async {
      final platform = _Platform(
        permission: AppLocationPermission.denied,
        requestedPermission: AppLocationPermission.deniedForever,
      );
      final coordinator = NavigationCoordinator(
        locationService: LocationService(platform: platform),
      );
      addTearDown(coordinator.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: NavigationScreen(
            coordinator: coordinator,
            locationSettings: _Settings(),
            mapBuilder: (_) => const SizedBox(),
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('location-action')));
      await tester.pumpAndSettle();
      expect(platform.requests, 1);
      expect(platform.permissionChecks, 1);
      expect(
        coordinator.locationAccessStatus,
        LocationAccessStatus.permissionDeniedForever,
      );
      expect(find.text('Abrir ajustes de la aplicación'), findsOneWidget);
      expect(platform.reads, 0);
      expect(platform.streams, 0);
    },
  );
}

class _Platform implements LocationPlatform {
  _Platform({
    this.enabled = true,
    this.permission = AppLocationPermission.whileInUse,
    this.grantOnRequest = false,
    this.requestedPermission,
    this.now,
  });
  bool enabled;
  AppLocationPermission permission;
  final bool grantOnRequest;
  final AppLocationPermission? requestedPermission;
  final DateTime Function()? now;
  int requests = 0, reads = 0, streams = 0, permissionChecks = 0;
  @override
  Future<bool> isServiceEnabled() async => enabled;
  @override
  Future<AppLocationPermission> checkPermission() async {
    permissionChecks++;
    return permission;
  }

  @override
  Future<AppLocationPermission> requestPermission() async {
    requests++;
    if (grantOnRequest) permission = AppLocationPermission.whileInUse;
    if (requestedPermission != null) permission = requestedPermission!;
    return permission;
  }

  @override
  Future<RawLocation> currentPosition() async {
    reads++;
    return RawLocation(
      latitude: 4.15,
      longitude: -73.63,
      accuracyMeters: 5,
      speedMetersPerSecond: 0,
      headingDegrees: 0,
      headingAccuracyDegrees: 5,
      timestamp: now?.call() ?? DateTime.now(),
    );
  }

  @override
  Stream<RawLocation> positionStream() {
    streams++;
    return const Stream.empty();
  }
}

class _Activator implements LocationServiceActivator {
  _Activator(this.platform, {required this.outcome});
  final _Platform platform;
  final LocationServiceActivation outcome;
  int calls = 0;
  @override
  Future<LocationServiceActivation> requestActivation() async {
    calls++;
    if (outcome == LocationServiceActivation.enabled) platform.enabled = true;
    return outcome;
  }
}

class _Settings implements LocationSettingsService {
  int locationCalls = 0, appCalls = 0;
  @override
  Future<bool> openLocationSettings() async {
    locationCalls++;
    return true;
  }

  @override
  Future<bool> openAppSettings() async {
    appCalls++;
    return true;
  }
}

class _Search implements PlaceSearchService {
  String? query;
  PlaceSearchLocation? location;
  @override
  Future<List<PlaceSearchResult>> search(
    String query, {
    PlaceSearchLocation? location,
  }) async {
    this.query = query;
    this.location = location;
    return [];
  }
}

class _SearchTransport implements RoutingTransport {
  Map<String, Object?>? body;
  int calls = 0;
  @override
  Future<RoutingTransportResponse> postJson(
    Uri uri, {
    required Map<String, String> headers,
    required Map<String, Object?> body,
  }) async {
    this.body = body;
    calls++;
    return const RoutingTransportResponse(200, '{"results":[]}');
  }
}
