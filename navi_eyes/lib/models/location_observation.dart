class LocationObservation {
  LocationObservation({
    required this.latitude,
    required this.longitude,
    required this.accuracyMeters,
    required this.speedMetersPerSecond,
    required this.headingDegrees,
    required this.timestamp,
    required this.available,
    required this.isStale,
  }) {
    if (available) {
      if (latitude == null ||
          longitude == null ||
          accuracyMeters == null ||
          !latitude!.isFinite ||
          !longitude!.isFinite ||
          !accuracyMeters!.isFinite ||
          latitude! < -90 ||
          latitude! > 90 ||
          longitude! < -180 ||
          longitude! > 180 ||
          accuracyMeters! < 0) {
        throw ArgumentError('Ubicación disponible con valores inválidos.');
      }
    } else if (latitude != null ||
        longitude != null ||
        accuracyMeters != null ||
        speedMetersPerSecond != null ||
        headingDegrees != null) {
      throw ArgumentError(
        'Una ubicación no disponible no puede contener medidas GPS.',
      );
    }
    if (speedMetersPerSecond case final speed?
        when !speed.isFinite || speed < 0) {
      throw ArgumentError.value(speed, 'speedMetersPerSecond');
    }
    if (headingDegrees case final heading?
        when !heading.isFinite || heading < 0 || heading >= 360) {
      throw ArgumentError.value(heading, 'headingDegrees');
    }
  }

  factory LocationObservation.unavailable({required DateTime timestamp}) =>
      LocationObservation(
        latitude: null,
        longitude: null,
        accuracyMeters: null,
        speedMetersPerSecond: null,
        headingDegrees: null,
        timestamp: timestamp,
        available: false,
        isStale: false,
      );

  final double? latitude;
  final double? longitude;
  final double? accuracyMeters;
  final double? speedMetersPerSecond;

  /// Rumbo reportado solo cuando el proveedor lo considera fiable.
  final double? headingDegrees;
  final DateTime timestamp;
  final bool available;
  final bool isStale;

  Duration ageAt(DateTime now) =>
      now.isBefore(timestamp) ? Duration.zero : now.difference(timestamp);

  LocationObservation withStaleness({
    required DateTime now,
    required Duration maximumAge,
  }) {
    if (maximumAge.isNegative) {
      throw ArgumentError.value(maximumAge, 'maximumAge');
    }
    return LocationObservation(
      latitude: latitude,
      longitude: longitude,
      accuracyMeters: accuracyMeters,
      speedMetersPerSecond: speedMetersPerSecond,
      headingDegrees: headingDegrees,
      timestamp: timestamp,
      available: available,
      isStale: ageAt(now) > maximumAge,
    );
  }
}
