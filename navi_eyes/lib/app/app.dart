import 'package:flutter/material.dart';

import '../screens/home_screen.dart';
import '../screens/splash_screen.dart';
import '../theme/app_theme.dart';
import 'theme_controller.dart';

class NaviEyesApp extends StatefulWidget {
  const NaviEyesApp({
    super.key,
    this.initialThemeMode = ThemeMode.system,
    this.showSplash = true,
  });

  final ThemeMode initialThemeMode;

  /// Muestra la bienvenida animada antes de Inicio. Los tests de Inicio la
  /// desactivan para partir directamente de la pantalla principal.
  final bool showSplash;

  @override
  State<NaviEyesApp> createState() => _NaviEyesAppState();
}

class _NaviEyesAppState extends State<NaviEyesApp> {
  late final ThemeController _themeController = ThemeController(
    initialMode: widget.initialThemeMode,
  );

  @override
  void dispose() {
    _themeController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _themeController,
    builder: (context, _) => MaterialApp(
      title: 'NAVI-EYES',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
      themeMode: _themeController.mode,
      builder: (context, child) => ThemeControllerScope(
        controller: _themeController,
        child: child ?? const SizedBox.shrink(),
      ),
      home: widget.showSplash ? const SplashScreen() : const HomeScreen(),
    ),
  );
}
