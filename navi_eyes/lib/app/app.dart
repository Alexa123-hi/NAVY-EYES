import 'package:flutter/material.dart';

import '../screens/home_screen.dart';
import '../screens/splash_screen.dart';
import '../services/communication/automatic_announcements.dart';
import '../services/hazard/automatic_speech.dart';
import '../services/navigation/navigation_session.dart';
import '../services/ocr/text_reader.dart';
import '../services/perception/perception_host.dart';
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

  /// OCR bajo demanda; toma su frame de la percepción activa.
  final _textReader = TextReader();

  /// Una sola percepción para toda la app: las pantallas la usan con leases
  /// y cambiar de pantalla no recarga la cámara ni los modelos.
  late final PerceptionHost _perception = PerceptionHost(
    textReader: _textReader,
  );

  /// Lo que la cámara dice por su cuenta, para toda la app (sus cooldowns no
  /// se reinician al cambiar de pantalla); suena por el árbitro de Ethan.
  late final AutomaticAnnouncements _announcements;

  /// La navegación de Explorar entorno y su hoja de destino: la ruta sigue al
  /// cerrar la búsqueda y se muestra sobre la cámara. Una sola: sus
  /// indicaciones suenan una vez, por el árbitro de Ethan.
  late final NavigationSession _navigation;
  VoidCallback? _detachNavigation;

  @override
  void initState() {
    super.initState();
    _voice.root = AppVoiceCommands(
      voice: _voice,
      navigator: () => _navigatorKey.currentState,
      textReader: _textReader,
      perception: _perception,
      theme: _themeController,
    );
    // La preferencia guardada, salvo que se haya pedido un tema concreto.
    if (widget.initialThemeMode == ThemeMode.system) {
      _themeController.load();
    }
    _announcements = AutomaticAnnouncements(
      host: _perception,
      arbiter: _voice.speech,
      voiceFree: () => voiceFreeForNarration(_voice),
    );
    // El audio del semáforo y de los avisos se trae desde el arranque (y queda
    // guardado en el teléfono): así suenan con la voz de Ethan desde el
    // primer momento, no con la del teléfono.
    _voice.prepareSpeech(announcementPhrases());
    _navigation = NavigationSession(speaker: _voice.guidanceSpeaker);
    _detachNavigation = _announcements.attachNavigation(_navigation.recovery);
  }

  @override
  void dispose() {
    _themeController.dispose();
    _detachNavigation?.call();
    _navigation.dispose();
    _announcements.dispose();
    _perception.dispose();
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
          child: TextReaderScope(
            reader: _textReader,
            child: PerceptionScope(
              host: _perception,
              child: AnnouncementsScope(
                announcements: _announcements,
                child: NavigationSessionScope(
                  session: _navigation,
                  child: _VoiceShell(
                    voice: _voice,
                    child: child ?? const SizedBox.shrink(),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
      home: widget.showSplash ? const SplashScreen() : const HomeScreen(),
    ),
  );
}

/// Pantallas y, encima, el panel flotante de Ethan. El panel solo aparece
/// cuando Ethan escucha, piensa o habla; nunca en la bienvenida ni con el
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
