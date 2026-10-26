class DetectionConfig {
  const DetectionConfig._();

  static const String modelAsset = 'assets/models/yolo26n_w8a32.tflite';
  static const int inputSize = 640;
  static const int classCount = 80;
  static const int candidateCount = 8400;
  static const double confidenceThreshold = 0.5;

  /// Los semáforos se aceptan desde 0,4: suelen verse pequeños y YOLO los da
  /// con poca confianza. En 240 fotos de calle colombianas, 0,5 encontraba el
  /// 23 % y 0,4 con zoom el 45 %, sin confundir rojo con verde.
  static const double trafficLightConfidenceThreshold = 0.4;

  /// Índice COCO de «traffic light».
  static const int trafficLightClassIndex = 9;

  /// Regiones (fracciones del frame: izquierda, arriba, derecha, abajo) que se
  /// vuelven a pasar por YOLO ampliadas para encontrar semáforos lejanos.
  static const List<List<double>> trafficLightZoomRegions = [
    [0.0, 0.0, 0.55, 0.6],
    [0.45, 0.0, 1.0, 0.6],
  ];

  /// El zoom de semáforos corre una de cada tantas inferencias (cuesta dos
  /// inferencias más).
  static const int trafficLightZoomEvery = 2;
  static const double iouThreshold = 0.45;
  static const int maximumDetections = 25;
  static const double leftBoundary = 1 / 3;
  static const double rightBoundary = 2 / 3;
  static const Duration minimumInferenceInterval = Duration(milliseconds: 450);
  static const bool showDevelopmentOverlay = true;
  static const bool enableRawDetectionLogging = true;
  static const Duration diagnosticLogInterval = Duration(seconds: 1);
  static const int rawDetectionsToLog = 3;
}
