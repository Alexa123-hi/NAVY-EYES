import 'location_observation.dart';

/// A place-search bias is approximate context, not an operational navigation fix.
const searchContextMaximumAge = Duration(minutes: 5);

/// Ephemeral bias for a single explicit search, never a geographic boundary.
class PlaceSearchLocation {
  PlaceSearchLocation({required this.latitude, required this.longitude}) {
    if (!latitude.isFinite ||
        latitude < -90 ||
        latitude > 90 ||
        !longitude.isFinite ||
        longitude < -180 ||
        longitude > 180) {
      throw const FormatException('Contexto de ubicación inválido.');
    }
  }
  final double latitude;
  final double longitude;

  static PlaceSearchLocation? fromObservation(
    LocationObservation? value, {
    required DateTime now,
    required Duration maximumAge,
    required double maximumAccuracyMeters,
    bool rejectOperationalStaleness = true,
  }) {
    if (value == null ||
        !value.available ||
        (rejectOperationalStaleness && value.isStale) ||
        value.ageAt(now) > maximumAge ||
        value.accuracyMeters == null ||
        value.accuracyMeters! > maximumAccuracyMeters) {
      return null;
    }
    return PlaceSearchLocation(
      latitude: value.latitude!,
      longitude: value.longitude!,
    );
  }

  Map<String, double> toJson() => {
    'latitude': latitude,
    'longitude': longitude,
  };
}
