import 'dart:async';

import 'package:geolocator/geolocator.dart';

import '../../models/location_observation.dart';

const defaultLocationMaximumAge = Duration(seconds: 15);

enum LocationAccessStatus {
  ready,
  servicesDisabled,
  permissionDenied,
  permissionDeniedForever,
  providerError,
}

class LocationServiceException implements Exception {
  const LocationServiceException(this.status, this.message);

  final LocationAccessStatus status;
  final String message;

  @override
  String toString() => message;
}

enum AppLocationPermission { denied, deniedForever, whileInUse, always }

class RawLocation {
  const RawLocation({
    required this.latitude,
    required this.longitude,
    required this.accuracyMeters,
    required this.speedMetersPerSecond,
    required this.headingDegrees,
    required this.headingAccuracyDegrees,
    required this.timestamp,
  });

  final double latitude;
  final double longitude;
  final double accuracyMeters;
  final double speedMetersPerSecond;
  final double headingDegrees;
  final double headingAccuracyDegrees;
  final DateTime timestamp;
}

abstract interface class LocationPlatform {
  Future<bool> isServiceEnabled();
  Future<AppLocationPermission> checkPermission();
  Future<AppLocationPermission> requestPermission();
  Future<RawLocation> currentPosition();
  Stream<RawLocation> positionStream();
}

class GeolocatorLocationPlatform implements LocationPlatform {
  const GeolocatorLocationPlatform();

  static const _currentPositionSettings = LocationSettings(
    accuracy: LocationAccuracy.high,
    distanceFilter: 5,
    timeLimit: Duration(seconds: 15),
  );
  static const _streamSettings = LocationSettings(
    accuracy: LocationAccuracy.high,
    distanceFilter: 5,
  );

  @override
  Future<bool> isServiceEnabled() => Geolocator.isLocationServiceEnabled();

  @override
  Future<AppLocationPermission> checkPermission() async =>
      _permission(await Geolocator.checkPermission());

  @override
  Future<AppLocationPermission> requestPermission() async =>
      _permission(await Geolocator.requestPermission());

  @override
  Future<RawLocation> currentPosition() async => _raw(
    await Geolocator.getCurrentPosition(
      locationSettings: _currentPositionSettings,
    ),
  );

  @override
  Stream<RawLocation> positionStream() =>
      Geolocator.getPositionStream(locationSettings: _streamSettings).map(_raw);

  static AppLocationPermission _permission(LocationPermission permission) =>
      switch (permission) {
        LocationPermission.denied => AppLocationPermission.denied,
        LocationPermission.deniedForever => AppLocationPermission.deniedForever,
        LocationPermission.whileInUse => AppLocationPermission.whileInUse,
        LocationPermission.always => AppLocationPermission.always,
        LocationPermission.unableToDetermine => AppLocationPermission.denied,
      };

  static RawLocation _raw(Position position) => RawLocation(
    latitude: position.latitude,
    longitude: position.longitude,
    accuracyMeters: position.accuracy,
    speedMetersPerSecond: position.speed,
    headingDegrees: position.heading,
    headingAccuracyDegrees: position.headingAccuracy,
    timestamp: position.timestamp,
  );
}

class LocationService {
  LocationService({
    LocationPlatform? platform,
    this.maximumAge = defaultLocationMaximumAge,
    DateTime Function()? now,
  }) : _platform = platform ?? const GeolocatorLocationPlatform(),
       _now = now ?? DateTime.now {
    if (maximumAge.isNegative) {
      throw ArgumentError.value(maximumAge, 'maximumAge');
    }
  }

  final LocationPlatform _platform;
  final Duration maximumAge;
  final DateTime Function() _now;
  LocationAccessStatus? _lastAccessStatus;
  LocationAccessStatus? get lastAccessStatus => _lastAccessStatus;

  Future<LocationAccessStatus> requestAccess() async {
    try {
      if (!await _platform.isServiceEnabled()) {
        return _lastAccessStatus = LocationAccessStatus.servicesDisabled;
      }
      var permission = await _platform.checkPermission();
      if (permission == AppLocationPermission.denied) {
        permission = await _platform.requestPermission();
      }
      return _lastAccessStatus = switch (permission) {
        AppLocationPermission.denied => LocationAccessStatus.permissionDenied,
        AppLocationPermission.deniedForever =>
          LocationAccessStatus.permissionDeniedForever,
        AppLocationPermission.whileInUse ||
        AppLocationPermission.always => LocationAccessStatus.ready,
      };
    } catch (error) {
      _lastAccessStatus = LocationAccessStatus.providerError;
      throw LocationServiceException(
        LocationAccessStatus.providerError,
        'No se pudo comprobar el acceso a la ubicación: $error',
      );
    }
  }

  Future<LocationObservation> currentLocation() async {
    await _requireAccess();
    try {
      return _observation(await _platform.currentPosition());
    } on LocationServiceException {
      rethrow;
    } catch (error) {
      throw LocationServiceException(
        LocationAccessStatus.providerError,
        'Ubicación no disponible: $error',
      );
    }
  }

  Stream<LocationObservation> watchLocations() =>
      Stream<void>.fromFuture(_requireAccess())
          .asyncExpand((_) => _platform.positionStream())
          .map(_observation)
          .transform(
            StreamTransformer<
              LocationObservation,
              LocationObservation
            >.fromHandlers(
              handleError: (error, stackTrace, sink) {
                if (error is LocationServiceException) {
                  sink.addError(error, stackTrace);
                } else {
                  sink.addError(
                    LocationServiceException(
                      LocationAccessStatus.providerError,
                      'Fallaron las actualizaciones de ubicación: $error',
                    ),
                    stackTrace,
                  );
                }
              },
            ),
          );

  Future<void> _requireAccess() async {
    final status = await requestAccess();
    if (status == LocationAccessStatus.ready) return;
    throw LocationServiceException(status, _message(status));
  }

  LocationObservation _observation(RawLocation raw) {
    final speed =
        raw.speedMetersPerSecond.isFinite && raw.speedMetersPerSecond >= 0
        ? raw.speedMetersPerSecond
        : null;
    final heading =
        raw.headingDegrees.isFinite &&
            raw.headingDegrees >= 0 &&
            raw.headingDegrees < 360 &&
            raw.headingAccuracyDegrees.isFinite &&
            raw.headingAccuracyDegrees >= 0 &&
            raw.headingAccuracyDegrees <= 45
        ? raw.headingDegrees
        : null;
    return LocationObservation(
      latitude: raw.latitude,
      longitude: raw.longitude,
      accuracyMeters: raw.accuracyMeters,
      speedMetersPerSecond: speed,
      headingDegrees: heading,
      timestamp: raw.timestamp,
      available: true,
      isStale: _now().difference(raw.timestamp) > maximumAge,
    );
  }
}

String _message(LocationAccessStatus status) => switch (status) {
  LocationAccessStatus.ready => 'Ubicación disponible.',
  LocationAccessStatus.servicesDisabled =>
    'Los servicios de ubicación están desactivados.',
  LocationAccessStatus.permissionDenied =>
    'El permiso de ubicación fue denegado.',
  LocationAccessStatus.permissionDeniedForever =>
    'El permiso de ubicación fue denegado permanentemente.',
  LocationAccessStatus.providerError =>
    'No fue posible consultar el proveedor de ubicación.',
};
