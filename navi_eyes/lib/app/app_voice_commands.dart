import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';

import '../models/location_observation.dart';
import '../models/navigation_route.dart';
import '../screens/camera_preview_screen.dart';
import '../screens/environment_screen.dart';
import '../services/camera/torch.dart';
import '../services/location/location_service.dart';
import '../services/location/location_service_activator.dart';
import '../services/location/location_settings_service.dart';
import '../services/ocr/text_reader.dart';
import '../services/perception/perception_host.dart';
import '../services/voice/voice_assistant.dart';
import '../services/voice/voice_commands.dart';
import '../services/weather/weather_service.dart';
import 'theme_controller.dart';

/// Órdenes que valen en cualquier pantalla: moverse por la app. Las pantallas
/// atienden primero las suyas.
class AppVoiceCommands implements VoiceCommandHandler {
  AppVoiceCommands({
    required this.voice,
    required this.navigator,
    Future<LocationObservation> Function()? currentLocation,
    OpenMeteoWeatherService? weather,
    TextReader? textReader,
    this.perception,
    this.theme,
    Brightness Function()? platformBrightness,
    LocationServiceActivator locationActivator =
        const GeolocatorLocationServiceActivator(),
    Future<bool> Function()? locationServiceEnabled,
    LocationSettingsService locationSettings =
        const GeolocatorLocationSettingsService(),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now,
       _locationActivator = locationActivator,
       _locationServiceEnabled =
           locationServiceEnabled ?? Geolocator.isLocationServiceEnabled,
       _locationSettings = locationSettings,
       _platformBrightness =
           platformBrightness ??
           (() =>
               WidgetsBinding.instance.platformDispatcher.platformBrightness),
       _currentLocation = currentLocation ?? LocationService().currentLocation,
       _weather = weather ?? OpenMeteoWeatherService(),
       textReader = textReader ?? TextReader();

  final VoiceAssistant voice;

  /// El tema de la app («modo oscuro», «modo claro»).
  final ThemeController? theme;
  final Brightness Function() _platformBrightness;

  /// OCR bajo demanda («lee el texto») con la cámara que esté abierta.
  final TextReader textReader;

  /// La percepción de la app: si una pantalla la está usando (también la
  /// navegación mientras se busca el destino, sin cámara visible), «¿qué hay
  /// frente a mí?», el semáforo y «lee el texto» la consultan sin cambiar de
  /// pantalla.
  final PerceptionHost? perception;

  /// Hay percepción en uso que se puede consultar.
  bool get _perceiving => perception?.isHeld ?? false;
  final NavigatorState? Function() navigator;
  final Future<LocationObservation> Function() _currentLocation;
  final OpenMeteoWeatherService _weather;
  final DateTime Function() _now;

  /// El aviso oficial de Android «¿Activar la ubicación?» (con el permiso).
  final LocationServiceActivator _locationActivator;
  final Future<bool> Function() _locationServiceEnabled;
  final LocationSettingsService _locationSettings;

  @override
  String get voiceScreenName => 'Ethan';

  @override
  String get voiceScreenHelp => '';

  @override
  Future<bool> handleVoiceCommand(VoiceCommand command) async {
    switch (command.intent) {
      case VoiceIntent.back:
        await _back();
      case VoiceIntent.home:
        await _home();
      // Con la percepción en uso se responde con su escena (solo si es
      // reciente: nunca se describe una escena vieja como actual).
      case VoiceIntent.describe when _perceiving:
        await voice.say(describeScene(perception!.scene!, DateTime.now()));
      case VoiceIntent.findObject when _perceiving:
        await voice.say(
          findObjectMessage(perception!.scene!, DateTime.now(), command),
        );
      case VoiceIntent.trafficLight when _perceiving:
        await voice.say(
          trafficLightQueryMessage(perception!.scene!, DateTime.now()),
        );
      case VoiceIntent.openCamera ||
          VoiceIntent.describe ||
          VoiceIntent.findObject:
        _open(const EnvironmentScreen());
      // El semáforo se mira con la cámara: se abre Explorar entorno y, en
      // cuanto lo vea, Ethan dice el color y qué hacer.
      case VoiceIntent.trafficLight:
        _open(const EnvironmentScreen(lookingForTrafficLight: true));
      // Con una cámara abierta (Explorar entorno o la de la navegación) se lee
      // lo que ve; si no, se abre Explorar entorno y lee en cuanto esté lista.
      case VoiceIntent.readText:
        if (textReader.hasCamera && (perception == null || _perceiving)) {
          // Ligado al turno: si la persona interrumpe con otra orden, la
          // lectura que termine tarde ya no se dice.
          final turn = voice.turn;
          await textReader.readAloud((text) => voice.say(text, turn: turn));
        } else {
          _open(const EnvironmentScreen(readTextOnOpen: true));
        }
      // Explorar entorno con la hoja de destino encima. «¿Dónde estoy?» la
      // abre también: ubica a la persona, la muestra en el mapa y dice la
      // dirección.
      case VoiceIntent.navigateTo || VoiceIntent.whereAmI:
        // Sin ubicación no hay ruta ni dirección: primero se ofrece activarla.
        if (!await _ensureLocation()) return true;
        _open(
          EnvironmentScreen(openDestination: true, destinationCommand: command),
        );
      case VoiceIntent.enableLocation:
        if (await _locationOn()) {
          await voice.say('La ubicación ya está activada.');
        } else {
          await _ensureLocation();
        }
      case VoiceIntent.openNavigation:
        _open(const EnvironmentScreen(openDestination: true));
      case VoiceIntent.weather:
        await _sayWeather();
      case VoiceIntent.torchOn || VoiceIntent.torchOff:
        await voice.say(await _setTorch(command.intent == VoiceIntent.torchOn));
      case VoiceIntent.darkTheme:
        await _setTheme(Brightness.dark);
      case VoiceIntent.lightTheme:
        await _setTheme(Brightness.light);
      case VoiceIntent.toggleTheme:
        final current = theme?.resolve(_platformBrightness());
        await _setTheme(
          current == Brightness.dark ? Brightness.light : Brightness.dark,
        );
      case VoiceIntent.startNavigation ||
          VoiceIntent.stopNavigation ||
          VoiceIntent.remaining ||
          VoiceIntent.muteGuidance ||
          VoiceIntent.unmuteGuidance:
        await voice.say(
          'No hay una navegación activa. Di, por ejemplo: llévame a la '
          'biblioteca.',
        );
      case VoiceIntent.muteAlerts || VoiceIntent.unmuteAlerts:
        await voice.say(
          'Los avisos de obstáculos funcionan con la cámara: en explorar '
          'entorno o mientras navegas.',
        );
      default:
        return false;
    }
    return true;
  }

  /// La linterna va con la cámara abierta y solo se enciende de noche;
  /// apagarla se puede siempre.
  Future<String> _setTorch(bool on) async {
    final host = perception;
    if (host == null || !_perceiving) {
      return on ? torchNeedsCameraMessage : torchOffMessage;
    }
    if (on && !torchAvailableAt(_now())) return torchDaytimeMessage;
    final done = await host.setTorch(on);
    if (!on) return torchOffMessage;
    return done ? torchOnMessage : torchFailedMessage;
  }

  Future<bool> _locationOn() async {
    try {
      return await _locationServiceEnabled();
    } on Object {
      // Sin forma de saberlo (p. ej. en pruebas): se sigue como antes.
      return true;
    }
  }

  /// Si la ubicación está apagada, abre el aviso de Android para activarla y
  /// lo explica en voz. `true` si quedó activada (o ya lo estaba).
  Future<bool> _ensureLocation() async {
    if (await _locationOn()) return true;
    final turn = voice.turn;
    await voice.say(
      'La ubicación está apagada. Te abro el aviso para activarla: toca '
      'Aceptar.',
      turn: turn,
    );
    LocationServiceActivation outcome;
    try {
      outcome = await _locationActivator.requestActivation();
    } on Object {
      outcome = LocationServiceActivation.notEnabled;
    }
    switch (outcome) {
      case LocationServiceActivation.enabled:
        await voice.say('Ubicación activada.', turn: turn);
        return true;
      case LocationServiceActivation.notEnabled:
        await voice.say(
          'No se activó la ubicación. Sin ella no puedo guiarte ni decirte '
          'dónde estás. Cuando quieras, dime: activa la ubicación.',
          turn: turn,
        );
      case LocationServiceActivation.permissionDenied:
        await voice.say(
          'Necesito el permiso de ubicación. Cuando Android te lo pregunte, '
          'elige permitir.',
          turn: turn,
        );
      case LocationServiceActivation.permissionDeniedForever:
        await voice.say(
          'El permiso de ubicación está bloqueado. Te abro los ajustes de '
          'NAVI-EYES para que lo permitas.',
          turn: turn,
        );
        try {
          await _locationSettings.openAppSettings();
        } on Object {
          /* Sin ajustes: ya se explicó en voz. */
        }
    }
    return false;
  }

  /// Cambia el tema (en cualquier pantalla) y lo confirma.
  Future<void> _setTheme(Brightness brightness) async {
    final theme = this.theme;
    final name = brightness == Brightness.dark ? 'oscuro' : 'claro';
    if (theme == null) {
      await voice.say('No puedo cambiar el tema en este momento.');
      return;
    }
    if (theme.resolve(_platformBrightness()) == brightness) {
      // Lo fija igual: así deja de seguir al sistema, como pidió.
      theme.setBrightness(brightness);
      await voice.say('Ya está en modo $name.');
      return;
    }
    theme.setBrightness(brightness);
    await voice.say('Modo $name activado.');
  }

  /// Clima real de la ubicación actual (Open-Meteo).
  Future<void> _sayWeather() async {
    // Mientras se ubica y consulta, se avisa: así no queda en silencio.
    final locating = _currentLocation();
    // Las respuestas llegan tarde (GPS, red): si la persona ya pidió otra
    // cosa o dijo «Ethan, para», no se dicen.
    final turn = voice.turn;
    Future<void> say(String text) => voice.say(text, turn: turn);
    await say('Déjame revisar el clima.');
    final LocationObservation location;
    try {
      location = await locating;
    } on LocationServiceException catch (error) {
      await say(switch (error.status) {
        LocationAccessStatus.servicesDisabled =>
          'Para decirte el clima necesito tu ubicación, y está apagada. '
              'Actívala y pregúntame de nuevo.',
        LocationAccessStatus.permissionDenied ||
        LocationAccessStatus.permissionDeniedForever =>
          'Para decirte el clima necesito el permiso de ubicación.',
        _ => 'No pude saber dónde estás para consultar el clima.',
      });
      return;
    } on Object {
      await say('No pude saber dónde estás para consultar el clima.');
      return;
    }
    if (!location.available) {
      await say('No pude saber dónde estás para consultar el clima.');
      return;
    }
    try {
      final weather = await _weather.current(
        GeoPoint(location.latitude!, location.longitude!),
      );
      await say(weatherSpeech(weather));
    } on Object {
      await say(
        'No pude consultar el clima ahora. Revisa tu conexión a Internet.',
      );
    }
  }

  /// Abre la pantalla desde Inicio, para que «volver» siempre lleve a Inicio.
  void _open(Widget screen) {
    final nav = navigator();
    if (nav == null) return;
    voice.expectScreenChange();
    nav
      ..popUntil((route) => route.isFirst)
      ..push(MaterialPageRoute<void>(builder: (_) => screen));
  }

  Future<void> _back() async {
    final nav = navigator();
    if (nav == null) return;
    if (!nav.canPop()) {
      await voice.say('Ya estás en el inicio.');
      return;
    }
    voice.expectScreenChange();
    // maybePop respeta las pantallas que piden confirmar antes de salir.
    await nav.maybePop();
  }

  Future<void> _home() async {
    final nav = navigator();
    if (nav == null) return;
    if (!nav.canPop()) {
      await voice.say('Ya estás en el inicio.');
      return;
    }
    voice.expectScreenChange();
    nav.popUntil((route) => route.isFirst);
  }
}
