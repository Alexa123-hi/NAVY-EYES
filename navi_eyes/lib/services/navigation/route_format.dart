import '../../models/navigation_observation.dart';

/// Distancia corta para la pantalla («450 m», «1.2 km»).
String routeDistanceLabel(double meters) => meters >= 1000
    ? '${(meters / 1000).toStringAsFixed(1)} km'
    : '${meters.round()} m';

/// Tiempo para la pantalla («6 min 20 s»).
String routeDurationLabel(Duration? duration) {
  if (duration == null) return 'no disponible';
  final minutes = duration.inMinutes;
  final seconds = duration.inSeconds.remainder(60);
  return minutes > 0 ? '$minutes min $seconds s' : '$seconds s';
}

/// Hacia dónde queda el siguiente punto.
String routeDirectionLabel(RelativeDirection direction) => switch (direction) {
  RelativeDirection.unknown => 'no disponible',
  RelativeDirection.straight => 'continúa recto',
  RelativeDirection.slightLeft => 'ligeramente a la izquierda',
  RelativeDirection.left => 'a la izquierda',
  RelativeDirection.slightRight => 'ligeramente a la derecha',
  RelativeDirection.right => 'a la derecha',
  RelativeDirection.behind => 'hacia atrás',
};
