enum NavigationServiceState {
  idle,
  locating,
  ready,
  routing,
  routeReady,
  navigating,
  stopped,
  permissionDenied,
  locationServicesDisabled,
  locationUnavailable,
  routeUnavailable,
  error,
}

enum RelativeDirection {
  unknown,
  straight,
  slightLeft,
  left,
  slightRight,
  right,
  behind,
}

class NavigationObservation {
  const NavigationObservation({
    required this.gpsAvailable,
    required this.gpsAccuracyMeters,
    required this.destinationConfigured,
    required this.routeAvailable,
    required this.distanceRemainingMeters,
    required this.durationRemaining,
    required this.nextManeuver,
    this.nextManeuverDistanceMeters,
    required this.relativeDirection,
    required this.routeDeviationMeters,
    required this.timestamp,
    required this.state,
    this.message,
  });

  final bool gpsAvailable;
  final double? gpsAccuracyMeters;
  final bool destinationConfigured;
  final bool routeAvailable;
  final double? distanceRemainingMeters;
  final Duration? durationRemaining;
  final String? nextManeuver;
  final double? nextManeuverDistanceMeters;
  final RelativeDirection relativeDirection;
  final double? routeDeviationMeters;
  final DateTime timestamp;
  final NavigationServiceState state;
  final String? message;
}
