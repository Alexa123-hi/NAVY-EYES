import 'dart:math' as math;

import '../../models/navigation_observation.dart';
import '../../models/navigation_route.dart';

const _earthRadiusMeters = 6371008.8;

double geographicDistanceMeters(GeoPoint from, GeoPoint to) {
  final lat1 = _radians(from.latitude);
  final lat2 = _radians(to.latitude);
  final deltaLat = lat2 - lat1;
  final deltaLon = _radians(to.longitude - from.longitude);
  final a =
      math.sin(deltaLat / 2) * math.sin(deltaLat / 2) +
      math.cos(lat1) *
          math.cos(lat2) *
          math.sin(deltaLon / 2) *
          math.sin(deltaLon / 2);
  return _earthRadiusMeters * 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
}

double bearingDegrees(GeoPoint from, GeoPoint to) {
  final lat1 = _radians(from.latitude);
  final lat2 = _radians(to.latitude);
  final deltaLon = _radians(to.longitude - from.longitude);
  final y = math.sin(deltaLon) * math.cos(lat2);
  final x =
      math.cos(lat1) * math.sin(lat2) -
      math.sin(lat1) * math.cos(lat2) * math.cos(deltaLon);
  return (_degrees(math.atan2(y, x)) + 360) % 360;
}

RelativeDirection relativeDirection({
  required double? headingDegrees,
  required double targetBearingDegrees,
}) {
  if (headingDegrees == null ||
      !headingDegrees.isFinite ||
      !targetBearingDegrees.isFinite) {
    return RelativeDirection.unknown;
  }
  final difference = (targetBearingDegrees - headingDegrees + 540) % 360 - 180;
  final magnitude = difference.abs();
  if (magnitude <= 20) return RelativeDirection.straight;
  if (magnitude >= 150) return RelativeDirection.behind;
  if (difference < 0) {
    return magnitude <= 60
        ? RelativeDirection.slightLeft
        : RelativeDirection.left;
  }
  return magnitude <= 60
      ? RelativeDirection.slightRight
      : RelativeDirection.right;
}

RouteProjection projectOnRoute(GeoPoint point, List<GeoPoint> route) {
  if (route.length < 2) throw ArgumentError('La ruta requiere dos puntos.');
  var bestDistance = double.infinity;
  var bestSegment = 0;
  var bestFraction = 0.0;
  var cumulative = 0.0;
  var distanceAlong = 0.0;
  var total = 0.0;
  final lengths = <double>[];
  for (var index = 0; index < route.length - 1; index++) {
    final length = geographicDistanceMeters(route[index], route[index + 1]);
    lengths.add(length);
    total += length;
  }
  for (var index = 0; index < route.length - 1; index++) {
    final projection = _projectToSegment(point, route[index], route[index + 1]);
    if (projection.distanceMeters < bestDistance) {
      bestDistance = projection.distanceMeters;
      bestSegment = index;
      bestFraction = projection.fraction;
      distanceAlong = cumulative + lengths[index] * projection.fraction;
    }
    cumulative += lengths[index];
  }
  return RouteProjection(
    deviationMeters: bestDistance,
    segmentIndex: bestSegment,
    segmentFraction: bestFraction,
    distanceAlongMeters: distanceAlong,
    routeLengthMeters: total,
  );
}

class RouteProjection {
  const RouteProjection({
    required this.deviationMeters,
    required this.segmentIndex,
    required this.segmentFraction,
    required this.distanceAlongMeters,
    required this.routeLengthMeters,
  });

  final double deviationMeters;
  final int segmentIndex;
  final double segmentFraction;
  final double distanceAlongMeters;
  final double routeLengthMeters;
}

({double distanceMeters, double fraction}) _projectToSegment(
  GeoPoint point,
  GeoPoint start,
  GeoPoint end,
) {
  final referenceLat = _radians((start.latitude + end.latitude) / 2);
  ({double x, double y}) local(GeoPoint value) => (
    x:
        _radians(_shortestLongitudeDelta(start.longitude, value.longitude)) *
        math.cos(referenceLat) *
        _earthRadiusMeters,
    y: _radians(value.latitude - start.latitude) * _earthRadiusMeters,
  );
  final p = local(point);
  final e = local(end);
  final lengthSquared = e.x * e.x + e.y * e.y;
  final fraction = lengthSquared == 0
      ? 0.0
      : ((p.x * e.x + p.y * e.y) / lengthSquared).clamp(0.0, 1.0);
  final dx = p.x - e.x * fraction;
  final dy = p.y - e.y * fraction;
  return (distanceMeters: math.sqrt(dx * dx + dy * dy), fraction: fraction);
}

double _shortestLongitudeDelta(double from, double to) =>
    (to - from + 540) % 360 - 180;

double _radians(double degrees) => degrees * math.pi / 180;
double _degrees(double radians) => radians * 180 / math.pi;
