import 'navigation_destination.dart';

class GeoPoint {
  const GeoPoint(this.latitude, this.longitude);

  final double latitude;
  final double longitude;
}

class NavigationStep {
  const NavigationStep({
    required this.instruction,
    required this.maneuver,
    required this.distanceMeters,
    required this.duration,
    required this.start,
    required this.end,
  });

  final String instruction;
  final String maneuver;
  final double distanceMeters;
  final Duration duration;
  final GeoPoint start;
  final GeoPoint end;
}

class NavigationRoute {
  NavigationRoute({
    required this.destination,
    required this.distanceMeters,
    required this.duration,
    required List<GeoPoint> geometry,
    required List<NavigationStep> steps,
  }) : geometry = List.unmodifiable(geometry),
       steps = List.unmodifiable(steps) {
    if (!distanceMeters.isFinite ||
        distanceMeters < 0 ||
        duration.isNegative ||
        (geometry.isNotEmpty && geometry.length < 2) ||
        steps.isEmpty ||
        geometry.any((point) => !_isValidPoint(point)) ||
        steps.any(
          (step) =>
              step.instruction.trim().isEmpty ||
              step.maneuver.trim().isEmpty ||
              !step.distanceMeters.isFinite ||
              step.distanceMeters < 0 ||
              step.duration.isNegative ||
              !_isValidPoint(step.start) ||
              !_isValidPoint(step.end),
        )) {
      throw ArgumentError('Ruta inválida.');
    }
  }

  final NavigationDestination destination;
  final double distanceMeters;
  final Duration duration;
  final List<GeoPoint> geometry;
  final List<NavigationStep> steps;
  bool get hasValidGeometry => geometry.length >= 2;
}

bool _isValidPoint(GeoPoint point) => isValidGeoPoint(point);

bool isValidGeoPoint(GeoPoint point) =>
    point.latitude.isFinite &&
    point.latitude >= -90 &&
    point.latitude <= 90 &&
    point.longitude.isFinite &&
    point.longitude >= -180 &&
    point.longitude <= 180;
