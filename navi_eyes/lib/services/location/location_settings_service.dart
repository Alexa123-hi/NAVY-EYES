import 'package:geolocator/geolocator.dart';

/// Official Android settings navigation. Does not read or stream positions.
abstract interface class LocationSettingsService {
  Future<bool> openLocationSettings();
  Future<bool> openAppSettings();
}

class GeolocatorLocationSettingsService implements LocationSettingsService {
  const GeolocatorLocationSettingsService();
  @override
  Future<bool> openLocationSettings() => Geolocator.openLocationSettings();
  @override
  Future<bool> openAppSettings() => Geolocator.openAppSettings();
}
