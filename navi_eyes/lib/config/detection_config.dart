class DetectionConfig {
  const DetectionConfig._();

  static const String modelAsset = 'assets/models/efficientdet_lite0.tflite';
  static const double confidenceThreshold = 0.5;
  static const double leftBoundary = 1 / 3;
  static const double rightBoundary = 2 / 3;
  static const Duration minimumInferenceInterval = Duration(milliseconds: 450);
  static const int interpreterThreads = 4;
  static const bool showDevelopmentOverlay = true;
  static const bool enableRawDetectionLogging = true;
  static const Duration diagnosticLogInterval = Duration(seconds: 1);
  static const int rawDetectionsToLog = 3;
}
