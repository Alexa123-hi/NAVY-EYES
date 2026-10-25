import 'package:flutter/material.dart';

import '../models/location_observation.dart';
import '../models/navigation_route.dart';
import '../screens/camera_preview_screen.dart';
import '../screens/navigation_screen.dart';
import '../services/location/location_service.dart';
import '../services/voice/voice_assistant.dart';
import '../services/voice/voice_commands.dart';
import '../services/weather/weather_service.dart';

/// Órdenes que valen en cualquier pantalla: moverse por la app. Las pantallas
/// atienden primero las suyas.
class AppVoiceCommands implements VoiceCommandHandler {
  AppVoiceCommands({
    required this.voice,
    required this.navigator,
    Future<LocationObservation> Function()? currentLocation,
    OpenMeteoWeatherService? weather,
  }) : _currentLocation = currentLocation ?? LocationService().currentLocation,
       _weather = weather ?? OpenMeteoWeatherService();

  final VoiceAssistant voice;
  final NavigatorState? Function() navigator;
  final Future<LocationObservation> Function() _currentLocation;
  final OpenMeteoWeatherService _weather;

  @override
  String get voiceScreenName => 'Mark';

  @override
  String get voiceScreenHelp => '';

  @override
  Future<bool> handleVoiceCommand(VoiceCommand command) async {
    switch (command.intent) {
      case VoiceIntent.back:
        await _back();
      case VoiceIntent.home:
        await _home();
      case VoiceIntent.openCamera || VoiceIntent.describe:
        _open(const CameraPreviewScreen());
      // El semáforo se mira con la cámara: se abre Explorar entorno y, en
      // cuanto lo vea, Mark dice el color y qué hacer.
      case VoiceIntent.trafficLight:
        _open(const CameraPreviewScreen(lookingForTrafficLight: true));
      // «¿Dónde estoy?» abre el mapa: la pantalla de navegación ubica a la
      // persona, la muestra en el mapa y dice la dirección.
      case VoiceIntent.navigateTo || VoiceIntent.whereAmI:
        _open(NavigationScreen(voiceCommand: command));
      case VoiceIntent.openNavigation:
        _open(const NavigationScreen());
      case VoiceIntent.weather:
        await _sayWeather();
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

  /// Clima real de la ubicación actual (Open-Meteo).
  Future<void> _sayWeather() async {
    // Mientras se ubica y consulta, se avisa: así no queda en silencio.
    final locating = _currentLocation();
    await voice.say('Déjame revisar el clima.');
    final LocationObservation location;
    try {
      location = await locating;
    } on LocationServiceException catch (error) {
      await voice.say(switch (error.status) {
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
      await voice.say('No pude saber dónde estás para consultar el clima.');
      return;
    }
    if (!location.available) {
      await voice.say('No pude saber dónde estás para consultar el clima.');
      return;
    }
    try {
      final weather = await _weather.current(
        GeoPoint(location.latitude!, location.longitude!),
      );
      await voice.say(weatherSpeech(weather));
    } on Object {
      await voice.say(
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
