import 'dart:async';

import 'package:geolocator/geolocator.dart';

import 'location_service.dart';

/// Resultado de pedir a Android que active el servicio de ubicación.
enum LocationServiceActivation {
  enabled,
  notEnabled,
  permissionDenied,
  permissionDeniedForever,
}

/// Solicita la activación del servicio de ubicación mediante el diálogo
/// oficial de Google Play Services, sin salir de la aplicación.
abstract interface class LocationServiceActivator {
  Future<LocationServiceActivation> requestActivation();
}

/// geolocator_android comprueba `SettingsClient.checkLocationSettings` al
/// pedir una posición y, si el servicio está apagado y Android ofrece
/// resolución, llama a `ResolvableApiException.startResolutionForResult`
/// (diálogo «Activar ubicación» del sistema). Si el usuario lo rechaza o
/// Android no ofrece resolución, se recibe `LocationServiceDisabledException`
/// y la interfaz ofrece Ajustes como último recurso.
///
/// La posición obtenida aquí se descarta; la ubicación oficial la sigue
/// leyendo `LocationService`/`NavigationCoordinator`.
class GeolocatorLocationServiceActivator implements LocationServiceActivator {
  const GeolocatorLocationServiceActivator();

  /// Incluye el tiempo que el usuario tarda en responder al diálogo.
  static const _resolutionTimeLimit = Duration(seconds: 40);

  @override
  Future<LocationServiceActivation> requestActivation() async {
    // El permiso se pide primero aunque el servicio ya esté encendido: sin él
    // la app no puede leer la posición. Además, Android no muestra el diálogo
    // de resolución sin permiso de ubicación.
    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied ||
        permission == LocationPermission.unableToDetermine) {
      permission = await Geolocator.requestPermission();
    }
    if (permission == LocationPermission.deniedForever) {
      return LocationServiceActivation.permissionDeniedForever;
    }
    if (permission != LocationPermission.whileInUse &&
        permission != LocationPermission.always) {
      return LocationServiceActivation.permissionDenied;
    }
    if (await Geolocator.isLocationServiceEnabled()) {
      return LocationServiceActivation.enabled;
    }
    try {
      await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: _resolutionTimeLimit,
        ),
      );
      return LocationServiceActivation.enabled;
    } on LocationServiceDisabledException {
      return LocationServiceActivation.notEnabled;
    } on Object {
      // Tiempo agotado u otro fallo del proveedor: lo que importa aquí es si
      // el usuario aceptó activar el servicio.
      return await Geolocator.isLocationServiceEnabled()
          ? LocationServiceActivation.enabled
          : LocationServiceActivation.notEnabled;
    }
  }
}

/// Estado de ubicación presentado al usuario.
enum LocationPanelState {
  unknown,
  checking,
  ready,
  expired,
  serviceDisabled,
  serviceActivationDeclined,
  permissionDenied,
  permissionDeniedForever,
  unavailable,
}

LocationPanelState locationPanelStateFor(
  LocationAccessStatus? status,
) => switch (status) {
  null => LocationPanelState.unknown,
  LocationAccessStatus.ready => LocationPanelState.ready,
  LocationAccessStatus.servicesDisabled => LocationPanelState.serviceDisabled,
  LocationAccessStatus.permissionDenied => LocationPanelState.permissionDenied,
  LocationAccessStatus.permissionDeniedForever =>
    LocationPanelState.permissionDeniedForever,
  LocationAccessStatus.providerError => LocationPanelState.unavailable,
};

/// Flujo «Activar ubicación»:
/// 1. [attempt] comprueba servicio y permiso con el flujo existente; si falta
///    el permiso lo solicita con el diálogo oficial de Android.
/// 2. Si el servicio está apagado, pide el diálogo oficial de activación.
/// 3. Si el usuario lo acepta, repite [attempt] para volver al flujo normal.
/// Ajustes nunca se abre aquí; solo se ofrece como fallback en la interfaz.
Future<LocationPanelState> activateLocation({
  required Future<LocationPanelState> Function() attempt,
  required LocationServiceActivator activator,
}) async {
  final first = await attempt();
  if (first != LocationPanelState.serviceDisabled) return first;
  LocationServiceActivation outcome;
  try {
    outcome = await activator.requestActivation();
  } on Object {
    outcome = LocationServiceActivation.notEnabled;
  }
  return switch (outcome) {
    LocationServiceActivation.enabled => await attempt(),
    LocationServiceActivation.notEnabled =>
      LocationPanelState.serviceActivationDeclined,
    LocationServiceActivation.permissionDenied =>
      LocationPanelState.permissionDenied,
    LocationServiceActivation.permissionDeniedForever =>
      LocationPanelState.permissionDeniedForever,
  };
}
