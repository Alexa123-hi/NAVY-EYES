/// Estado de un semáforo vehicular según la red neuronal del curso.
enum TrafficLightState { red, yellow, green, off, unknown }

extension TrafficLightStateLabel on TrafficLightState {
  String get spanishLabel => switch (this) {
    TrafficLightState.red => 'rojo',
    TrafficLightState.yellow => 'amarillo',
    TrafficLightState.green => 'verde',
    TrafficLightState.off => 'sin luz',
    TrafficLightState.unknown => 'desconocido',
  };

  /// Rojo, amarillo o verde: tiene una luz encendida que se puede anunciar.
  bool get isLit =>
      this == TrafficLightState.red ||
      this == TrafficLightState.yellow ||
      this == TrafficLightState.green;
}

/// Resultado de la red sobre el recorte de un semáforo detectado por YOLO.
///
/// [probabilities] son las salidas sigmoide de la red en el orden
/// rojo, amarillo, verde, apagado; [probability] es la de [state].
class TrafficLightObservation {
  const TrafficLightObservation({
    required this.state,
    required this.probability,
    required this.probabilities,
  });

  final TrafficLightState state;
  final double probability;
  final List<double> probabilities;
}
