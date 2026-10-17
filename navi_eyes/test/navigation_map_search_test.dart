import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart' hide NavigationDestination;
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/models/navigation_destination.dart';
import 'package:navi_eyes/models/place_search_result.dart';
import 'package:navi_eyes/screens/navigation_map.dart';
import 'package:navi_eyes/screens/navigation_screen.dart';
import 'package:navi_eyes/services/location/location_service.dart';
import 'package:navi_eyes/services/navigation/navigation_coordinator.dart';
import 'package:navi_eyes/services/navigation/place_search_service.dart';
import 'package:navi_eyes/services/navigation/routing_service.dart';

const encoded = '_p~iF~ps|U_ulLnnqC_mqNvxq`@';
Map<String, Object> routePayload(Object? polyline) => {
  'distanceMeters': 1000,
  'durationSeconds': 600,
  'polyline': ?polyline,
  'steps': [
    {
      'instruction': 'Continúa por la vía peatonal',
      'maneuver': 'STRAIGHT',
      'distanceMeters': 1000,
      'durationSeconds': 600,
      'startLocation': {'latitude': 38.5, 'longitude': -120.2},
      'endLocation': {'latitude': 43.252, 'longitude': -126.453},
    },
  ],
};

void main() {
  for (final geometry in [null, '', 'bad', 17, '_gjaR???']) {
    test(
      'ruta conserva instrucciones y métricas con geometría inválida $geometry',
      () async {
        final platform = _Location();
        final transport = _Transport(geometry);
        final coordinator = _coordinator(platform, transport);
        addTearDown(coordinator.dispose);
        addTearDown(platform.close);
        coordinator.setDestination(_destination());
        await coordinator.requestRoute();
        expect(coordinator.route!.geometry, isEmpty);
        expect(coordinator.route!.hasValidGeometry, isFalse);
        expect(coordinator.observation.distanceRemainingMeters, 1000);
        expect(
          coordinator.observation.durationRemaining,
          const Duration(seconds: 600),
        );
        expect(
          coordinator.observation.nextManeuver,
          'Continúa por la vía peatonal',
        );
        expect(coordinator.observation.routeDeviationMeters, isNull);
        await coordinator.startNavigation();
        await Future<void>.delayed(Duration.zero);
        platform.positions.add(platform.raw(38.51, -120.21));
        await Future<void>.delayed(Duration.zero);
        expect(transport.calls, 1);
        await coordinator.stopNavigation();
      },
    );
  }
  test('sin endpoint no activa Fake ni solicita red', () async {
    final coordinator = NavigationCoordinator();
    addTearDown(coordinator.dispose);
    expect(coordinator.usesSimulatedRoutes, isFalse);
    expect(coordinator.routingProviderConfigured, isFalse);
    coordinator.setDestination(_destination());
    await coordinator.requestRoute();
    expect(coordinator.route, isNull);
    expect(coordinator.observation.message, contains('no está configurado'));
  });
  test(
    'peticiones simultáneas no duplican red y descartan respuesta de destino anterior',
    () async {
      final platform = _Location();
      final transport = _DelayedTransport();
      final coordinator = _coordinator(platform, transport);
      addTearDown(coordinator.dispose);
      addTearDown(platform.close);
      await coordinator.refreshLocation();
      coordinator.setDestination(_destination());
      final pending = coordinator.requestRoute();
      await coordinator.requestRoute();
      expect(transport.calls, 1);
      coordinator.setDestination(
        NavigationDestination(name: 'Nuevo', latitude: 4, longitude: -73),
      );
      transport.response.complete(
        RoutingTransportResponse(200, jsonEncode(routePayload(encoded))),
      );
      await pending;
      expect(coordinator.route, isNull);
      expect(coordinator.destination!.name, 'Nuevo');
      await coordinator.requestRoute();
      expect(coordinator.route!.destination.name, 'Nuevo');
      expect(transport.calls, 2);
    },
  );
  testWidgets('selección por nombre convierte destino y pide una sola ruta', (
    tester,
  ) async {
    final platform = _Location();
    final transport = _Transport(encoded);
    final coordinator = _coordinator(platform, transport);
    addTearDown(coordinator.dispose);
    addTearDown(platform.close);
    final service = _Search([
      PlaceSearchResult(
        displayName: 'Universidad',
        latitude: 43.252,
        longitude: -126.453,
        context: 'Ciudad',
        provider: 'heigit-pelias',
      ),
    ]);
    await tester.pumpWidget(
      MaterialApp(
        home: NavigationScreen(
          coordinator: coordinator,
          searchService: service,
          mapBuilder: (_) => const SizedBox(),
        ),
      ),
    );
    expect(
      find.text('Latitud'),
      findsNothing,
    ); // technical mode starts collapsed
    await tester.ensureVisible(find.text('¿A dónde quieres ir?'));
    await tester.enterText(find.byType(TextField).first, 'Universidad');
    await tester.ensureVisible(find.text('Buscar destino'));
    await tester.tap(find.text('Buscar destino'));
    await tester.pumpAndSettle();
    final resultButton = find.widgetWithText(OutlinedButton, 'Universidad');
    await tester.ensureVisible(resultButton);
    await tester.tap(resultButton);
    await tester.pumpAndSettle();
    expect(coordinator.destination!.name, 'Universidad');
    expect(coordinator.destination!.latitude, 43.252);
    expect(coordinator.destination!.longitude, -126.453);
    expect(transport.calls, 1);
    expect(service.calls, 1);
    expect(
      find.bySemanticsLabel('Destino seleccionado: Universidad'),
      findsOneWidget,
    );
    expect(coordinator.isNavigating, isFalse);
  });
  for (final service in [
    _Search([]),
    _Search([], error: const PlaceSearchException('Sin conexión')),
  ]) {
    testWidgets('búsqueda vacía o fallida presenta estado accesible sin ruta', (
      tester,
    ) async {
      final platform = _Location();
      final transport = _Transport(encoded);
      final coordinator = _coordinator(platform, transport);
      addTearDown(coordinator.dispose);
      addTearDown(platform.close);
      await tester.pumpWidget(
        MaterialApp(
          home: NavigationScreen(
            coordinator: coordinator,
            searchService: service,
            mapBuilder: (_) => const SizedBox(),
          ),
        ),
      );
      await tester.ensureVisible(find.text('¿A dónde quieres ir?'));
      await tester.enterText(find.byType(TextField).first, 'Biblioteca');
      await tester.ensureVisible(find.text('Buscar destino'));
      await tester.tap(find.text('Buscar destino'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining(
          service.error == null ? 'No se encontraron' : 'Sin conexión',
        ),
        findsOneWidget,
      );
      expect(coordinator.destination, isNull);
      expect(transport.calls, 0);
    });
  }
  testWidgets(
    'mapa conserva exactamente ORS y actualiza marcador desde el único stream GPS',
    (tester) async {
      final platform = _Location();
      final transport = _Transport(encoded);
      final coordinator = _coordinator(platform, transport);
      addTearDown(coordinator.dispose);
      addTearDown(platform.close);
      coordinator.setDestination(_destination());
      await coordinator.requestRoute();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: NavigationMap(
                coordinator: coordinator,
                tileProvider: _Tiles(),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final polyline = tester
          .widget<PolylineLayer>(find.byType(PolylineLayer))
          .polylines
          .single;
      final routeLayer = tester.widget<PolylineLayer>(
        find.byType(PolylineLayer),
      );
      expect(routeLayer.simplificationTolerance, 0);
      final controller = tester
          .widget<FlutterMap>(find.byType(FlutterMap))
          .mapController!;
      for (final point in polyline.points) {
        expect(controller.camera.visibleBounds.contains(point), isTrue);
      }
      // Manual pan changes the viewport; a subsequent GPS fix must not undo it.
      await tester.drag(find.byType(FlutterMap), const Offset(100, 60));
      await tester.pumpAndSettle();
      final manualCenter = controller.camera.center;
      expect(polyline.points.map((p) => [p.latitude, p.longitude]).toList(), [
        [38.5, -120.2],
        [40.7, -120.95],
        [43.252, -126.453],
      ]);
      final tiles = tester.widget<TileLayer>(find.byType(TileLayer));
      expect(
        tiles.tileProvider.headers['User-Agent'],
        contains('com.navieyes.navi_eyes'),
      );
      await coordinator.startNavigation();
      await tester.pump();
      platform.positions.add(platform.raw(38.50001, -120.20001));
      await tester.pumpAndSettle();
      final markers = tester
          .widget<MarkerLayer>(find.byType(MarkerLayer))
          .markers;
      expect(markers.first.point.latitude, 38.50001);
      expect(markers.last.point.latitude, 43.252);
      expect(transport.calls, 1);
      expect(platform.streamCalls, 1);
      expect(controller.camera.center, manualCenter);
      expect(
        identical(
          routeLayer,
          tester.widget<PolylineLayer>(find.byType(PolylineLayer)),
        ),
        isTrue,
      );
      await tester.tap(find.byTooltip('Centrar en mi ubicación'));
      await tester.pumpAndSettle();
      expect(controller.camera.center.latitude, 38.50001);
      expect(controller.camera.center.longitude, -120.20001);
      expect(controller.camera.zoom, 16);
      expect(
        identical(tiles, tester.widget<TileLayer>(find.byType(TileLayer))),
        isTrue,
      );
      expect(
        identical(
          polyline.points,
          tester
              .widget<PolylineLayer>(find.byType(PolylineLayer))
              .polylines
              .single
              .points,
        ),
        isTrue,
      );
      final failedTile = TileImage(
        vsync: tester,
        coordinates: const TileCoordinates(0, 0, 0),
        imageProvider: _Tiles().getImage(const TileCoordinates(0, 0, 0), tiles),
        onLoadComplete: (_) {},
        onLoadError: (_, _, _) {},
        tileDisplay: const TileDisplay.instantaneous(),
        errorImage: null,
        cancelLoading: Completer<void>(),
      );
      tiles.errorTileCallback!(
        failedTile,
        Exception('network unavailable'),
        null,
      );
      await tester.pump();
      await tester.pumpAndSettle();
      expect(
        find.textContaining('No se pudo cargar parte del mapa'),
        findsOneWidget,
      );
      expect(coordinator.route!.geometry, hasLength(3));
      expect(
        coordinator.observation.nextManeuver,
        'Continúa por la vía peatonal',
      );
      expect(transport.calls, 1);
      failedTile.dispose();
      await tester.runAsync(coordinator.stopNavigation);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets('mapa sin geometría presenta aviso sin inventar una línea', (
    tester,
  ) async {
    final platform = _Location();
    final coordinator = _coordinator(platform, _Transport(''));
    addTearDown(coordinator.dispose);
    addTearDown(platform.close);
    coordinator.setDestination(_destination());
    await coordinator.requestRoute();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: NavigationMap(
              coordinator: coordinator,
              tileProvider: _Tiles(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(PolylineLayer), findsNothing);
    expect(
      find.text('La ruta no tiene geometría válida para dibujar.'),
      findsOneWidget,
    );
    expect(coordinator.route!.distanceMeters, 1000);
    await tester.pumpWidget(const SizedBox());
  });
}

NavigationDestination _destination() => NavigationDestination(
  name: 'Universidad',
  latitude: 43.252,
  longitude: -126.453,
);
NavigationCoordinator _coordinator(_Location platform, _Transport transport) =>
    NavigationCoordinator(
      locationService: LocationService(platform: platform),
      routingService: ProxyRoutingService(
        proxyEndpoint: Uri.parse(
          'https://proxy.example.test/v1/routes:compute',
        ),
        transport: transport,
      ),
    );

class _Transport implements RoutingTransport {
  _Transport(this.geometry);
  final Object? geometry;
  int calls = 0;
  @override
  Future<RoutingTransportResponse> postJson(
    Uri uri, {
    required Map<String, String> headers,
    required Map<String, Object?> body,
  }) async {
    calls++;
    return RoutingTransportResponse(200, jsonEncode(routePayload(geometry)));
  }
}

class _Search implements PlaceSearchService {
  _Search(this.results, {this.error});
  final List<PlaceSearchResult> results;
  final Object? error;
  int calls = 0;
  @override
  Future<List<PlaceSearchResult>> search(
    String query, {
    PlaceSearchLocation? location,
  }) async {
    calls++;
    if (error != null) throw error!;
    return results;
  }
}

class _DelayedTransport extends _Transport {
  _DelayedTransport() : super(encoded);
  final response = Completer<RoutingTransportResponse>();
  @override
  Future<RoutingTransportResponse> postJson(
    Uri uri, {
    required Map<String, String> headers,
    required Map<String, Object?> body,
  }) {
    calls++;
    return response.future;
  }
}

class _Location implements LocationPlatform {
  final positions = StreamController<RawLocation>.broadcast();
  int streamCalls = 0;
  RawLocation raw(double lat, double lon) => RawLocation(
    latitude: lat,
    longitude: lon,
    accuracyMeters: 5,
    speedMetersPerSecond: 1,
    headingDegrees: 0,
    headingAccuracyDegrees: 5,
    timestamp: DateTime.now(),
  );
  @override
  Future<bool> isServiceEnabled() async => true;
  @override
  Future<AppLocationPermission> checkPermission() async =>
      AppLocationPermission.whileInUse;
  @override
  Future<AppLocationPermission> requestPermission() async =>
      AppLocationPermission.whileInUse;
  @override
  Future<RawLocation> currentPosition() async => raw(38.5, -120.2);
  @override
  Stream<RawLocation> positionStream() {
    streamCalls++;
    return positions.stream;
  }

  Future<void> close() => positions.close();
}

class _Tiles extends TileProvider {
  final _image = MemoryImage(
    base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    ),
  );
  @override
  ImageProvider getImage(TileCoordinates coordinates, TileLayer options) =>
      _image;
}
