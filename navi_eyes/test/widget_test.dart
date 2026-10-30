import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/app/app.dart';
import 'package:navi_eyes/app/theme_controller.dart';
import 'package:navi_eyes/screens/camera_preview_screen.dart';
import 'package:navi_eyes/screens/home_screen.dart';
import 'package:navi_eyes/screens/location_status_screen.dart';
import 'package:navi_eyes/screens/splash_screen.dart';
import 'package:navi_eyes/screens/technical_info_screen.dart';
import 'package:navi_eyes/services/location/location_service_activator.dart';
import 'package:navi_eyes/services/system/system_status_service.dart';
import 'package:navi_eyes/theme/app_theme.dart';

void main() {
  testWidgets('muestra la pantalla principal accesible', (tester) async {
    await tester.pumpWidget(const NaviEyesApp(showSplash: false));
    await tester.pumpAndSettle();

    expect(find.text('NAVI-EYES'), findsOneWidget);
    expect(find.text('Tu asistente de movilidad'), findsOneWidget);
    expect(find.text('Muévete con mayor confianza'), findsOneWidget);
    expect(find.text('Explorar entorno'), findsOneWidget);
    expect(find.text('Navegar a un destino'), findsOneWidget);
    expect(
      find.text('Encuentra una ruta peatonal hacia tu destino'),
      findsOneWidget,
    );
    // NAVI-EYES no garantiza la seguridad de una ruta.
    expect(find.textContaining('segura'), findsNothing);
    expect(find.text('Modo técnico / desarrollo'), findsOneWidget);
    expect(find.byTooltip('Estado de ubicación'), findsOneWidget);
    expect(find.byTooltip('Activar modo oscuro'), findsOneWidget);
  });

  testWidgets('la bienvenida animada da paso a Inicio', (tester) async {
    await tester.pumpWidget(const NaviEyesApp());
    expect(find.byType(SplashScreen), findsOneWidget);
    expect(find.byType(HomeScreen), findsNothing);

    // La animación arranca al rasterizar el primer cuadro (en tests, por el
    // plazo de respaldo).
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(SplashScreen), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.byType(SplashScreen), findsNothing);
    expect(find.text('Muévete con mayor confianza'), findsOneWidget);
  });

  testWidgets('la bienvenida se salta con un toque', (tester) async {
    await tester.pumpWidget(const NaviEyesApp());
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      find.bySemanticsLabel(RegExp('NAVI-EYES. Cargando')),
      findsOneWidget,
    );

    await tester.tap(find.byType(SplashScreen));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byType(SplashScreen), findsNothing);
    expect(find.byType(HomeScreen), findsOneWidget);
    await tester.pumpAndSettle();
  });

  testWidgets('abre la vista de cámara desde explorar entorno', (tester) async {
    await tester.pumpWidget(const NaviEyesApp(showSplash: false));

    await tester.tap(find.text('Explorar entorno'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.byType(CameraPreviewScreen), findsOneWidget);
    expect(find.text('Explorar entorno'), findsOneWidget);
    expect(
      find.text('La función de entorno se incorporará en una fase posterior.'),
      findsNothing,
    );
    // Drena el timeout del sondeo de estado de Inicio (sin plugins en test).
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('el tema claro/oscuro cambia desde la interfaz', (tester) async {
    await tester.pumpWidget(
      const NaviEyesApp(initialThemeMode: ThemeMode.light, showSplash: false),
    );
    await tester.pumpAndSettle();
    BuildContext context() => tester.element(find.byType(HomeScreen));
    expect(Theme.of(context()).brightness, Brightness.light);

    await tester.tap(find.byTooltip('Activar modo oscuro'));
    await tester.pumpAndSettle();
    expect(Theme.of(context()).brightness, Brightness.dark);
    expect(
      Theme.of(context()).colorScheme.surface,
      AppTheme.darkScheme.surface,
    );
    expect(find.byTooltip('Activar modo claro'), findsOneWidget);

    await tester.tap(find.byTooltip('Activar modo claro'));
    await tester.pumpAndSettle();
    expect(Theme.of(context()).brightness, Brightness.light);
  });

  testWidgets('estado del sistema refleja servicios reales y es accesible', (
    tester,
  ) async {
    final service = _Status(
      const SystemStatus(
        cameraAvailable: true,
        location: LocationPanelState.ready,
      ),
    );
    await tester.pumpWidget(_home(service));
    await tester.pumpAndSettle();
    expect(find.text('Sistema listo'), findsOneWidget);
    expect(find.text('Cámara y GPS disponibles'), findsOneWidget);

    service.status = const SystemStatus(
      cameraAvailable: true,
      location: LocationPanelState.serviceDisabled,
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('Ubicación desactivada'), findsOneWidget);
    expect(find.text('Toca para activarla'), findsOneWidget);

    await tester.tap(find.text('Ubicación desactivada'));
    await tester.pumpAndSettle();
    expect(find.byType(LocationStatusScreen), findsOneWidget);
    expect(find.text('Activar ubicación'), findsOneWidget);
    expect(find.text('Ahora no'), findsOneWidget);
  });

  testWidgets('Inicio pide la ubicación una sola vez si falta el permiso', (
    tester,
  ) async {
    final service = _Status(
      const SystemStatus(
        cameraAvailable: true,
        location: LocationPanelState.permissionDenied,
      ),
    );
    final activator = _Activator();
    await tester.pumpWidget(_home(service, activator: activator));
    await tester.pumpAndSettle();
    expect(activator.calls, 1);

    // Al volver de otra app no se insiste en la misma sesión.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(activator.calls, 1);
  });

  testWidgets('Inicio no pide la ubicación si ya está lista', (tester) async {
    final activator = _Activator();
    await tester.pumpWidget(
      _home(
        _Status(
          const SystemStatus(
            cameraAvailable: true,
            location: LocationPanelState.ready,
          ),
        ),
        activator: activator,
      ),
    );
    await tester.pumpAndSettle();
    expect(activator.calls, 0);
  });

  testWidgets('modo técnico conserva la información de desarrollo', (
    tester,
  ) async {
    await tester.pumpWidget(
      _home(
        _Status(
          const SystemStatus(
            cameraAvailable: true,
            location: LocationPanelState.ready,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Modo técnico / desarrollo'));
    await tester.tap(find.text('Modo técnico / desarrollo'));
    await tester.pumpAndSettle();
    expect(find.byType(TechnicalInfoScreen), findsOneWidget);
    expect(find.textContaining('YOLO26n'), findsOneWidget);
    // El interruptor de la prueba de campo empuja la lista hacia abajo.
    await tester.scrollUntilVisible(
      find.text('Vigencia contexto GPS de búsqueda: 5 min'),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    expect(
      find.text('Vigencia contexto GPS de búsqueda: 5 min'),
      findsOneWidget,
    );
  });

  for (final dark in [false, true]) {
    testWidgets('Inicio sin overflow con texto ampliado (oscuro: $dark)', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 2.625;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(
            size: Size(411, 891),
            textScaler: TextScaler.linear(2),
          ),
          child: _home(
            _Status(
              const SystemStatus(
                cameraAvailable: false,
                location: LocationPanelState.permissionDeniedForever,
              ),
            ),
            dark: dark,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Permiso de ubicación bloqueado'), findsOneWidget);
    });
  }

  testWidgets('Inicio cabe en el S24 FE con la fuente normal', (tester) async {
    // 1080×2340 px a 2.625 → 411×891 dp, con barra de estado y barra de
    // navegación de tres botones.
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 2.625;
    tester.view.padding = const FakeViewPadding(top: 84, bottom: 126);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      _home(
        _Status(
          const SystemStatus(
            cameraAvailable: true,
            location: LocationPanelState.ready,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final visibleBottom = 891 - 48;
    expect(
      tester.getRect(find.text('Modo técnico / desarrollo')).bottom,
      lessThan(visibleBottom),
    );
    expect(
      tester.getRect(find.text('Sistema listo')).bottom,
      lessThan(visibleBottom),
    );
    // La fuente de pruebas (Ahem) es más ancha que Roboto y envuelve más
    // líneas; en el teléfono las tarjetas miden ~92–100 dp. Este límite solo
    // evita volver a las tarjetas de 160–200 dp.
    for (final label in ['Explorar entorno', 'Navegar a un destino']) {
      final card = find.ancestor(
        of: find.text(label),
        matching: find.byType(InkWell),
      );
      expect(tester.getSize(card.first).height, lessThan(140));
    }
  });

  testWidgets('Estado de ubicación: activar sin abrir Ajustes', (tester) async {
    final activator = _Activator();
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: LocationStatusScreen(
          initialState: LocationPanelState.serviceDisabled,
          activator: activator,
        ),
      ),
    );
    expect(find.text('Ubicación desactivada'), findsOneWidget);
    expect(find.text('Se requiere tu atención'.toUpperCase()), findsOneWidget);
    expect(
      find.text('Tu ubicación solo se utiliza mientras usas NAVI-EYES.'),
      findsOneWidget,
    );
    expect(find.text('Abrir ajustes de ubicación'), findsNothing);
    expect(find.text('Abrir ajustes de la aplicación'), findsNothing);
  });

  test('el resumen del entorno no afirma ausencia de obstáculos', () {
    expect(
      describeDetections(const []),
      'No se detectan objetos en este momento.',
    );
    expect(describeDetections(null), contains('preparando'));
  });
}

Widget _home(
  SystemStatusService service, {
  bool dark = false,
  LocationServiceActivator? activator,
}) => MaterialApp(
  theme: AppTheme.light,
  darkTheme: AppTheme.dark,
  themeMode: dark ? ThemeMode.dark : ThemeMode.light,
  builder: (context, child) =>
      ThemeControllerScope(controller: ThemeController(), child: child!),
  home: HomeScreen(
    statusService: service,
    locationActivator: activator ?? _Activator(),
  ),
);

class _Status implements SystemStatusService {
  _Status(this.status);
  SystemStatus status;
  @override
  Future<SystemStatus> check() async => status;
}

class _Activator implements LocationServiceActivator {
  int calls = 0;
  @override
  Future<LocationServiceActivation> requestActivation() async {
    calls++;
    return LocationServiceActivation.enabled;
  }
}
