import 'dart:typed_data';

import 'location_observation.dart';
import 'navigation_observation.dart';

class NavigationFeatures {
  const NavigationFeatures({
    required this.gpsAvailable,
    required this.gpsAccuracyNormalized,
    required this.destinationAvailable,
    required this.routeAvailable,
    required this.distanceRemainingNormalized,
    required this.nextTurnDirection,
    required this.routeDeviationNormalized,
    required this.locationAgeNormalized,
    required this.availabilityMask,
  });

  final double gpsAvailable;
  final double gpsAccuracyNormalized;
  final double destinationAvailable;
  final double routeAvailable;
  final double nextTurnDirection;
  final double distanceRemainingNormalized;
  final double routeDeviationNormalized;
  final double locationAgeNormalized;
  final List<bool> availabilityMask;

  factory NavigationFeatures.fromObservations({
    required NavigationObservation navigation,
    required LocationObservation? location,
    required DateTime now,
  }) {
    final accuracy = navigation.gpsAccuracyMeters;
    final distance = navigation.distanceRemainingMeters;
    final deviation = navigation.routeDeviationMeters;
    final direction = _directionValue(navigation.relativeDirection);
    final age = location?.ageAt(now).inMilliseconds;
    final masks = <bool>[
      true,
      accuracy != null,
      true,
      true,
      distance != null,
      direction != null,
      deviation != null,
      age != null,
    ];
    return NavigationFeatures(
      gpsAvailable: navigation.gpsAvailable ? 1 : 0,
      gpsAccuracyNormalized: accuracy == null
          ? 0
          : (accuracy / 100).clamp(0, 1),
      destinationAvailable: navigation.destinationConfigured ? 1 : 0,
      routeAvailable: navigation.routeAvailable ? 1 : 0,
      distanceRemainingNormalized: distance == null
          ? 0
          : (distance / 10000).clamp(0, 1),
      nextTurnDirection: direction ?? 0,
      routeDeviationNormalized: deviation == null
          ? 0
          : (deviation / 100).clamp(0, 1),
      locationAgeNormalized: age == null ? 0 : (age / 60000).clamp(0, 1),
      availabilityMask: List.unmodifiable(masks),
    );
  }

  Float32List get values => Float32List.fromList([
    gpsAvailable,
    gpsAccuracyNormalized,
    destinationAvailable,
    routeAvailable,
    distanceRemainingNormalized,
    nextTurnDirection,
    routeDeviationNormalized,
    locationAgeNormalized,
  ]);

  Float32List get mask => Float32List.fromList(
    availabilityMask.map((available) => available ? 1.0 : 0.0).toList(),
  );
}

double? _directionValue(RelativeDirection direction) => switch (direction) {
  RelativeDirection.unknown => null,
  RelativeDirection.left => -1,
  RelativeDirection.slightLeft => -0.5,
  RelativeDirection.straight => 0,
  RelativeDirection.slightRight => 0.5,
  RelativeDirection.right => 1,
  RelativeDirection.behind => 0,
};
