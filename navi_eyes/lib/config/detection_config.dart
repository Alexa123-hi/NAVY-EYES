class DetectionConfig {
  const DetectionConfig._();

  static const String modelAsset = 'assets/models/yolo26n_w8a32.tflite';
  static const int inputSize = 640;
  static const int classCount = 80;
  static const int candidateCount = 8400;
  static const double confidenceThreshold = 0.5;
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
