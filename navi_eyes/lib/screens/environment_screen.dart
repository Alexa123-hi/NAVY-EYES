import 'dart:async';

import 'package:flutter/material.dart';

import '../services/hazard/scene_narrator.dart';
import '../services/navigation/google_maps_services.dart';
import '../services/navigation/navigation_session.dart';
import '../services/ocr/text_reader.dart';
import '../services/voice/voice_assistant.dart';
import '../services/voice/voice_commands.dart';
import '../services/voice/where_am_i.dart';
import '../theme/app_theme.dart';
import '../widgets/hazard_banner.dart';
import '../widgets/navi_components.dart';
import '../widgets/ocr_result_card.dart';
import '../widgets/route_banner.dart';
import 'camera_preview_screen.dart';
import 'navigation_map.dart';
import 'navigation_screen.dart';

/// Explorar entorno: la experiencia principal de NAVI-EYES.
///
/// La cámara y la percepción están siempre (la misma [CameraPreviewScreen]
/// y el mismo engine compartido). La navegación no es otra pantalla: el
/// destino se elige en una hoja encima ([NavigationScreen] en modo hoja, con
/// la percepción activa y solo avisos críticos) y, con la ruta activa, la
/// indicación aparece sobre la cámara y sus acciones en el panel; al
/// terminar, desaparecen y la percepción sigue.
///
/// La interfaz solo observa: lo que se dice lo deciden el piso de seguridad,
/// la política y el árbitro de voz; el peligro que se muestra es el que el
/// árbitro está diciendo.
class EnvironmentScreen extends StatefulWidget {
  const EnvironmentScreen({
    super.key,
    this.lookingForTrafficLight = false,
    this.readTextOnOpen = false,
    this.openDestination = false,
    this.destinationCommand,
  });

  final bool lookingForTrafficLight;
  final bool readTextOnOpen;

  /// «Navegar a un destino»: al abrir, se muestra la hoja de destino encima.
  final bool openDestination;

  /// Orden con la que se abrió la hoja («llévame a…», «¿dónde estoy?»).
  final VoiceCommand? destinationCommand;

  /// Tiempo que se ve «Navegación finalizada».
  static const endedNoticeFor = Duration(seconds: 6);

  @override
  State<EnvironmentScreen> createState() => EnvironmentScreenState();
}

class EnvironmentScreenState extends State<EnvironmentScreen> {
  NavigationSession? _session;
  TextReader? _reader;
  bool _lookedUp = false;
  bool _sheetOpen = false;
  bool _wasNavigating = false;
  bool _ended = false;
  Timer? _endedTimer;

  /// La navegación compartida de la app (`null` sin ella: solo percepción).
  NavigationSession? get session => _session;

  /// La hoja de destino está abierta encima.
  bool get destinationSheetOpen => _sheetOpen;

  @override
  void initState() {
    super.initState();
    if (widget.openDestination) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => openDestinationSheet(command: widget.destinationCommand),
      );
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_lookedUp) return;
    _lookedUp = true;
    _reader = TextReaderScope.read(context);
    _session = NavigationSessionScope.maybeOf(context)
      ?..addListener(_onSessionChanged);
    _wasNavigating = _session?.isNavigating ?? false;
  }

  void _onSessionChanged() {
    final navigating = _navigating;
    if (_wasNavigating && !navigating) {
      _ended = true;
      _endedTimer?.cancel();
      _endedTimer = Timer(EnvironmentScreen.endedNoticeFor, () {
        if (mounted) setState(() => _ended = false);
      });
    } else if (navigating) {
      _ended = false;
      _endedTimer?.cancel();
    }
    _wasNavigating = navigating;
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _endedTimer?.cancel();
    // Lo leído no sobrevive a la pantalla.
    _reader?.clearResult();
    final session = _session;
    session?.removeListener(_onSessionChanged);
    // Salir de Explorar entorno termina la ruta, como al salir de la
    // navegación antes.
    if (session != null && session.isNavigating) {
      unawaited(session.coordinator.stopNavigation());
    }
    super.dispose();
  }

  bool get _navigating => _session?.isNavigating ?? false;

  /// Abre la hoja de destino encima. La percepción sigue (solo avisos
  /// críticos mientras se busca) y, al empezar la ruta, la hoja se cierra.
  Future<void> openDestinationSheet({VoiceCommand? command}) async {
    if (_sheetOpen || !mounted) return;
    final session = _session;
    _sheetOpen = true;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => session == null
            ? NavigationScreen(voiceCommand: command)
            : NavigationScreen(
                session: session,
                voiceCommand: command,
                destinationSheet: true,
              ),
      ),
    );
    _sheetOpen = false;
  }

  /// Órdenes de esta pantalla: elegir destino y las de la ruta en curso
  /// (detener, cuánto falta, repetir, silenciar o activar la voz), con las
  /// respuestas de siempre.
  Future<bool> _onVoiceCommand(VoiceCommand command) async {
    final session = _session;
    final voice = VoiceScope.read(context);
    if (session == null || voice == null) return false;
    switch (command.intent) {
      // Navegando, «¿dónde estoy?» se responde sin tapar la cámara.
      case VoiceIntent.whereAmI when session.isNavigating:
        final location = session.coordinator.location;
        if (location == null || !location.available) {
          await voice.say(
            'No pude obtener tu ubicación. Intenta de nuevo en un lugar '
            'abierto.',
          );
        } else {
          await voice.say(
            await describePosition(location, GoogleReverseGeocoder()),
          );
        }
        return true;
      case VoiceIntent.navigateTo ||
          VoiceIntent.whereAmI ||
          VoiceIntent.openNavigation:
        voice.expectScreenChange();
        unawaited(
          openDestinationSheet(
            command: command.intent == VoiceIntent.openNavigation
                ? null
                : command,
          ),
        );
        return true;
      default:
        if (!session.isNavigating) return false;
        return session.handleRouteCommand(command, voice.say);
    }
  }

  void _readAgain() {
    final reader = _reader;
    final voice = VoiceScope.read(context);
    if (reader == null || voice == null) return;
    // Ligado al turno, como «lee el texto» por voz.
    final turn = voice.turn;
    unawaited(reader.readAloud((text) => voice.say(text, turn: turn)));
  }

  /// Margen de las franjas de arriba (ruta, peligro, aviso).
  static const _barPadding = EdgeInsets.fromLTRB(8, 8, 8, 0);

  @override
  Widget build(BuildContext context) {
    final session = _session;
    final navigating = _navigating;
    final speech = VoiceScope.read(context)?.speech;
    final reader = _reader;
    final route = navigating
        ? RouteBanner(
            coordinator: session!.coordinator,
            guidanceEnabled: session.guidance.enabled,
            compact: true,
            arrived: session.arrived,
            onStop: session.coordinator.stopNavigation,
          )
        : null;
    final top = speech == null
        ? (route == null ? null : Padding(padding: _barPadding, child: route))
        : HazardOverlay(
            speaking: speech.speaking,
            padding: _barPadding,
            child: route,
          );
    final overlay = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        ?top,
        if (_ended && !navigating)
          const Padding(padding: _barPadding, child: _EndedNotice()),
      ],
    );
    return CameraPreviewScreen(
      lookingForTrafficLight: widget.lookingForTrafficLight,
      readTextOnOpen: widget.readTextOnOpen,
      // Con la hoja de destino encima, la hoja se presenta sola.
      announceEnter: !widget.openDestination,
      narratorConfig: navigating
          ? walkingNarration
          : const SceneNarratorConfig(),
      onAlert: navigating
          ? (alert, spoken) => session!.recovery.afterAlert(spoken)
          : null,
      topOverlay: overlay,
      // El texto leído va abajo: arriba solo una franja, sin tapar la cámara.
      panelHeader: reader == null
          ? null
          : OcrResultOverlay(reader: reader, onReadAgain: _readAgain),
      panelActions: navigating ? _routeActions(session!) : _destinationAction(),
      withoutCameraNote: navigating
          ? 'Sin cámara: solo las indicaciones de la ruta.'
          : null,
      onVoiceCommand: _onVoiceCommand,
      extraHelp: navigating
          ? _routeHelp(session!)
          : session == null
          ? null
          : 'Para ir a un lugar, di: llévame a, y el nombre del lugar.',
    );
  }

  String _routeHelp(NavigationSession session) {
    final destination = session.coordinator.route?.destination.name;
    return '${destination == null ? 'Estás navegando.' : 'Estás navegando hacia $destination.'} '
        'Puedes decir: cuánto falta; repetir; silenciar o activar voz; '
        'detener navegación.';
  }

  /// Sin ruta: el acceso a la hoja de destino, sin salir de la cámara.
  List<Widget> _destinationAction() => _session == null
      ? const []
      : [
          SecondaryActionButton(
            label: 'Navegar a un destino',
            icon: Icons.near_me_outlined,
            onPressed: openDestinationSheet,
          ),
        ];

  /// Las acciones de la ruta, en el panel de siempre. «Detener navegación»
  /// queda separado del resto para no tocarlo sin querer; el mapa es para
  /// acompañantes y va plegado.
  List<Widget> _routeActions(NavigationSession session) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = session.guidance.enabled;
    return [
      Row(
        children: [
          Expanded(
            child: SecondaryActionButton(
              label: 'Repetir indicación',
              icon: Icons.replay_rounded,
              onPressed: session.guidance.repeat,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: SecondaryActionButton(
              label: enabled ? 'Silenciar voz' : 'Activar voz',
              icon: enabled
                  ? Icons.volume_up_rounded
                  : Icons.volume_off_rounded,
              onPressed: () => session.setGuidanceEnabled(!enabled),
            ),
          ),
        ],
      ),
      const SizedBox(height: 4),
      ExpansionTile(
        minTileHeight: 52,
        leading: const ExcludeSemantics(child: Icon(Icons.map_outlined)),
        title: const Text('Mapa para acompañantes'),
        children: [NavigationMap(coordinator: session.coordinator)],
      ),
      const SizedBox(height: 16),
      PrimaryActionButton(
        label: 'Detener navegación',
        icon: Icons.stop_circle_outlined,
        backgroundColor: scheme.error,
        foregroundColor: scheme.onError,
        onPressed: session.coordinator.stopNavigation,
      ),
    ];
  }
}

/// «Navegación finalizada», unos segundos tras terminar la ruta. Sin región
/// viva: si se detuvo por voz, Ethan ya lo dijo.
class _EndedNotice extends StatelessWidget {
  const _EndedNotice();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppTheme.radiusLarge),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: const StatusLine(
        tone: StatusTone.success,
        text: 'Navegación finalizada. La cámara sigue activa.',
        liveRegion: false,
      ),
    );
  }
}
