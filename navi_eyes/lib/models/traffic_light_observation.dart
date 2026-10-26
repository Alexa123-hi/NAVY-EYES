/// Estado de un semáforo según la red neuronal del curso.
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
/// [pedestrian] distingue el semáforo peatonal (muñeco) del vehicular
/// (círculos). [probabilities] son las salidas de la red en el orden del
/// modelo: rojo, amarillo, verde, apagado, peatonal rojo, peatonal verde;
/// [probability] es la de la clase elegida.
class TrafficLightObservation {
  const TrafficLightObservation({
    required this.state,
    required this.probability,
    required this.probabilities,
    this.pedestrian = false,
  });

  final TrafficLightState state;
  final bool pedestrian;
  final double probability;
  final List<double> probabilities;

  /// «semáforo peatonal en rojo», «semáforo en verde», «semáforo sin luz».
  String get spanishDescription {
    final kind = pedestrian ? 'semáforo peatonal' : 'semáforo';
    return switch (state) {
      TrafficLightState.off => 'semáforo sin luz visible',
      TrafficLightState.unknown => kind,
      _ => '$kind en ${state.spanishLabel}',
    };
  }
}
