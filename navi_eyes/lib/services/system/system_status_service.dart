import 'package:camera/camera.dart';
import 'package:geolocator/geolocator.dart';

import '../location/location_service_activator.dart';

/// Estado general mostrado en Inicio.
class SystemStatus {
  const SystemStatus({required this.cameraAvailable, required this.location});

  /// `null` si no se pudo comprobar.
  final bool? cameraAvailable;
  final LocationPanelState location;

  bool get locationReady => location == LocationPanelState.ready;
}

/// Consulta pasiva: no solicita permisos, no abre la cámara y no lee
/// posiciones. Solo informa qué está disponible.
abstract interface class SystemStatusService {
  Future<SystemStatus> check();
}

class PlatformSystemStatusService implements SystemStatusService {
  const PlatformSystemStatusService();

  /// Evita que Inicio muestre «Comprobando…» indefinidamente.
  static const _timeout = Duration(seconds: 5);

  @override
  Future<SystemStatus> check() async {
    final (camera, location) = await (_camera(), _location()).wait;
    return SystemStatus(cameraAvailable: camera, location: location);
  }

  static Future<bool?> _camera() async {
    try {
      final cameras = await availableCameras().timeout(_timeout);
      return cameras.any((c) => c.lensDirection == CameraLensDirection.back);
    } on Object {
      return null;
    }
  }

  static Future<LocationPanelState> _location() async {
    try {
      final enabled = await Geolocator.isLocationServiceEnabled().timeout(
        _timeout,
      );
      if (!enabled) return LocationPanelState.serviceDisabled;
      final permission = await Geolocator.checkPermission().timeout(_timeout);
      return switch (permission) {
        LocationPermission.whileInUse ||
        LocationPermission.always => LocationPanelState.ready,
        LocationPermission.deniedForever =>
          LocationPanelState.permissionDeniedForever,
        LocationPermission.denied || LocationPermission.unableToDetermine =>
          LocationPanelState.permissionDenied,
      };
    } on Object {
      return LocationPanelState.unknown;
    }
  }
}
