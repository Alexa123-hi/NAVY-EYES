import 'dart:async';

import 'package:flutter/material.dart' hide NavigationDestination;
import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/app/app.dart';
import 'package:navi_eyes/models/navigation_destination.dart';
import 'package:navi_eyes/screens/navigation_screen.dart';
import 'package:navi_eyes/services/location/location_service.dart';
import 'package:navi_eyes/services/navigation/navigation_coordinator.dart';
import 'package:navi_eyes/services/navigation/routing_service.dart';
import 'package:navi_eyes/theme/app_theme.dart';

void main() {
  testWidgets('se abre desde la acción de navegación de inicio', (
    tester,
  ) async {
    await tester.pumpWidget(const NaviEyesApp(showSplash: false));

    await tester.tap(find.text('Navegar a un destino'));
    await tester.pumpAndSettle();

    expect(find.byType(NavigationScreen), findsOneWidget);
    expect(find.text('¿A dónde quieres ir?'), findsOneWidget);
    // Drena el timeout del sondeo de estado de Inicio (sin plugins en test).
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('la pantalla permite GPS, destino y ruta Fake accesibles', (
    tester,
  ) async {
    final platform = _UiLocationPlatform();
    final coordinator = NavigationCoordinator(
      locationService: LocationService(platform: platform),
      routingService: FakeRoutingService(),
    );
    addTearDown(coordinator.dispose);
    addTearDown(platform.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: NavigationScreen(
          coordinator: coordinator,
          mapBuilder: (_) => const Text('Mapa de prueba'),
        ),
      ),
    );

    expect(
      find.text(
        'FakeRoutingService activa. Proxy de rutas reales: NOT CONFIGURED.',
      ),
      findsNothing,
    );
    expect(find.text('Navegación'), findsOneWidget);
    expect(
      find.text(
        'Esta función es complementaria. La ruta simulada no describe '
        'condiciones peatonales ni evalúa el entorno o autoriza cruces. '
        'No sustituye el bastón blanco, el perro guía ni la orientación '
        'profesional.',
      ),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('location-action')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Modo técnico / desarrollo'));
    await tester.tap(find.text('Modo técnico / desarrollo'));
    await tester.pumpAndSettle();
    expect(find.text('Latitud: 19.4326'), findsOneWidget);
    expect(
      find.text(
        'FakeRoutingService activa. Proxy de rutas reales: NOT CONFIGURED.',
      ),
      findsOneWidget,
    );
    expect(find.text('Precisión: 5.0 m'), findsOneWidget);

    await tester.enterText(find.byType(TextField).at(1), 'Biblioteca');
    await tester.enterText(find.byType(TextField).at(2), '19.43');
    await tester.enterText(find.byType(TextField).at(3), '-99.13');
    await tester.ensureVisible(find.text('Definir destino'));
    await tester.tap(find.text('Definir destino'));
    await tester.pumpAndSettle();
    expect(
      find.bySemanticsLabel('Destino seleccionado: Biblioteca'),
      findsOneWidget,
    );

    await tester.ensureVisible(find.text('Solicitar ruta'));
    await tester.tap(find.text('Solicitar ruta'));
    await tester.pumpAndSettle();
    expect(find.text('Ruta disponible'), findsOneWidget);
    expect(find.textContaining('Continúa hacia Biblioteca'), findsOneWidget);
    expect(find.textContaining('Distancia restante:'), findsWidgets);

    final navigationButtons = tester.widgetList<FilledButton>(
      find.byType(FilledButton),
    );
    expect(navigationButtons.length, greaterThanOrEqualTo(3));
    expect(
      tester.getSize(find.byType(FilledButton).first).height,
      greaterThanOrEqualTo(AppTheme.minActionHeight),
    );
  });
  for (final dark in [false, true]) {
    testWidgets(
      'navegación activa prioriza la indicación y no desborda (oscuro: $dark)',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 2340);
        tester.view.devicePixelRatio = 2.625;
        addTearDown(tester.view.reset);
        final platform = _UiLocationPlatform();
        final coordinator = NavigationCoordinator(
          locationService: LocationService(platform: platform),
          routingService: FakeRoutingService(),
        );
        addTearDown(coordinator.dispose);
        addTearDown(platform.dispose);
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            darkTheme: AppTheme.dark,
            themeMode: dark ? ThemeMode.dark : ThemeMode.light,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: const TextScaler.linear(2)),
              child: child!,
            ),
            home: NavigationScreen(
              coordinator: coordinator,
              mapBuilder: (_) => const SizedBox(height: 300),
              // Sin cámara real en tests; la vista con cámara se prueba aparte.
              cameraWhileNavigating: false,
            ),
          ),
        );
        coordinator.setDestination(
          NavigationDestination(
            name: 'Biblioteca',
            latitude: 19.43,
            longitude: -99.13,
          ),
        );
        await coordinator.requestRoute();
        await tester.pumpAndSettle();
        expect(find.text('Iniciar navegación'), findsOneWidget);
        await coordinator.startNavigation();
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(coordinator.isNavigating, isTrue);
        expect(find.text('SIGUIENTE INDICACIÓN'), findsOneWidget);
        expect(
          find.textContaining('Continúa hacia Biblioteca'),
          findsOneWidget,
        );
        expect(
          find.bySemanticsLabel(RegExp('^Distancia restante: ')),
          findsOneWidget,
        );
        expect(
          find.bySemanticsLabel(RegExp('^Tiempo estimado: ')),
          findsOneWidget,
        );
        // La búsqueda queda fuera de la vista de navegación activa.
        expect(find.text('Buscar destino'), findsNothing);
        await tester.ensureVisible(find.text('Detener navegación'));
        await tester.tap(find.text('Detener navegación'));
        await tester.pumpAndSettle();
        expect(coordinator.isNavigating, isFalse);
      },
    );
  }
}

class _UiLocationPlatform implements LocationPlatform {
  final _positions = StreamController<RawLocation>.broadcast();

  @override
  Future<bool> isServiceEnabled() async => true;

  @override
  Future<AppLocationPermission> checkPermission() async =>
      AppLocationPermission.whileInUse;

  @override
  Future<AppLocationPermission> requestPermission() async =>
      AppLocationPermission.whileInUse;

  @override
  Future<RawLocation> currentPosition() async => RawLocation(
    latitude: 19.4326,
    longitude: -99.1332,
    accuracyMeters: 5,
    speedMetersPerSecond: 0,
    headingDegrees: 0,
    headingAccuracyDegrees: 10,
    timestamp: DateTime.now(),
  );

  @override
  Stream<RawLocation> positionStream() => _positions.stream;

  Future<void> dispose() => _positions.close();
}
