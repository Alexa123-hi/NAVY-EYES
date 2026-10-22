import 'package:flutter/material.dart';

import '../screens/home_screen.dart';
import '../screens/splash_screen.dart';
import '../services/voice/voice_assistant.dart';
import '../theme/app_theme.dart';
import '../widgets/voice_orb.dart';
import 'app_voice_commands.dart';
import 'theme_controller.dart';

class NaviEyesApp extends StatefulWidget {
  const NaviEyesApp({
    super.key,
    this.initialThemeMode = ThemeMode.system,
    this.showSplash = true,
    this.voice,
  });

  final ThemeMode initialThemeMode;

  /// Muestra la bienvenida animada antes de Inicio. Los tests de Inicio la
  /// desactivan para partir directamente de la pantalla principal.
  final bool showSplash;

  /// Asistente de voz; por defecto micrófono y voz reales.
  final VoiceAssistant? voice;

  @override
  State<NaviEyesApp> createState() => _NaviEyesAppState();
}

class _NaviEyesAppState extends State<NaviEyesApp> {
  late final ThemeController _themeController = ThemeController(
    initialMode: widget.initialThemeMode,
  );
  final _navigatorKey = GlobalKey<NavigatorState>();
  late final VoiceAssistant _voice = widget.voice ?? VoiceAssistant();

  @override
  void initState() {
    super.initState();
    _voice.root = AppVoiceCommands(
      voice: _voice,
      navigator: () => _navigatorKey.currentState,
    );
  }

  @override
  void dispose() {
    _themeController.dispose();
    if (widget.voice == null) _voice.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _themeController,
    builder: (context, _) => MaterialApp(
      title: 'NAVI-EYES',
      debugShowCheckedModeBanner: false,
      navigatorKey: _navigatorKey,
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
      themeMode: _themeController.mode,
      builder: (context, child) => ThemeControllerScope(
        controller: _themeController,
        child: VoiceScope(
          voice: _voice,
          child: _VoiceShell(
            voice: _voice,
            child: child ?? const SizedBox.shrink(),
          ),
        ),
      ),
      home: widget.showSplash ? const SplashScreen() : const HomeScreen(),
    ),
  );
}

/// Pantallas y, encima, el panel flotante de Mark. El panel solo aparece
/// cuando Mark escucha, piensa o habla; nunca en la bienvenida ni con el
/// teclado abierto (quien escribe no necesita el micrófono).
class _VoiceShell extends StatelessWidget {
  const _VoiceShell({required this.voice, required this.child});

  final VoiceAssistant voice;
  final Widget child;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: voice,
    builder: (context, _) {
      final keyboard = MediaQuery.viewInsetsOf(context).bottom > 0;
      // Siempre la misma estructura: si cambiara, el Navigator se recrearía
      // y se perdería la pantalla abierta.
      return Stack(
        children: [
          Positioned.fill(child: child),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: VoicePanel(
              voice: voice,
              enabled: voice.dockVisible && !keyboard,
            ),
          ),
        ],
      );
    },
  );
}
