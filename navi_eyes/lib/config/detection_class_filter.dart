enum DetectionClassDecision { keep, ignore, pending }

enum DetectionClassCategory {
  mobility,
  everydayObject,
  potentialHazard,
  contextual,
  ignore,
}

class DetectionClassMetadata {
  const DetectionClassMetadata(this.decision, this.category);

  final DetectionClassDecision decision;
  final DetectionClassCategory category;
}

class DetectionClassFilter {
  const DetectionClassFilter._();

  /// KEEP no significa anunciar siempre. Solo [ignore] se descarta aquí.
  static bool allows(String label) =>
      metadata[label]?.decision != DetectionClassDecision.ignore;

  static DetectionClassMetadata? metadataFor(String label) => metadata[label];

  static final Map<String, DetectionClassDecision> decisions = Map.unmodifiable(
    {for (final entry in metadata.entries) entry.key: entry.value.decision},
  );

  static const Map<String, DetectionClassMetadata> metadata = {
    'person': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.mobility,
    ),
    'bicycle': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.mobility,
    ),
    'car': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.mobility,
    ),
    'motorcycle': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.mobility,
    ),
    'airplane': DetectionClassMetadata(
      DetectionClassDecision.ignore,
      DetectionClassCategory.ignore,
    ),
    'bus': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.mobility,
    ),
    'train': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.mobility,
    ),
    'truck': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.mobility,
    ),
    'boat': DetectionClassMetadata(
      DetectionClassDecision.pending,
      DetectionClassCategory.mobility,
    ),
    'traffic light': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.mobility,
    ),
    'fire hydrant': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.mobility,
    ),
    'stop sign': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.mobility,
    ),
    'parking meter': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.mobility,
    ),
    'bench': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.mobility,
    ),
    'bird': DetectionClassMetadata(
      DetectionClassDecision.pending,
      DetectionClassCategory.contextual,
    ),
    'cat': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.everydayObject,
    ),
    'dog': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.mobility,
    ),
    'horse': DetectionClassMetadata(
      DetectionClassDecision.pending,
      DetectionClassCategory.contextual,
    ),
    'sheep': DetectionClassMetadata(
      DetectionClassDecision.pending,
      DetectionClassCategory.contextual,
    ),
    'cow': DetectionClassMetadata(
      DetectionClassDecision.pending,
      DetectionClassCategory.contextual,
    ),
    'elephant': DetectionClassMetadata(
      DetectionClassDecision.pending,
      DetectionClassCategory.contextual,
    ),
    'bear': DetectionClassMetadata(
      DetectionClassDecision.pending,
      DetectionClassCategory.contextual,
    ),
    'zebra': DetectionClassMetadata(
      DetectionClassDecision.pending,
      DetectionClassCategory.contextual,
    ),
    'giraffe': DetectionClassMetadata(
      DetectionClassDecision.pending,
      DetectionClassCategory.contextual,
    ),
    'backpack': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.everydayObject,
    ),
    'umbrella': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.everydayObject,
    ),
    'handbag': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.everydayObject,
    ),
    'tie': DetectionClassMetadata(
      DetectionClassDecision.ignore,
      DetectionClassCategory.ignore,
    ),
    'suitcase': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.everydayObject,
    ),
    'frisbee': DetectionClassMetadata(
      DetectionClassDecision.ignore,
      DetectionClassCategory.ignore,
    ),
    'skis': DetectionClassMetadata(
      DetectionClassDecision.pending,
      DetectionClassCategory.mobility,
    ),
    'snowboard': DetectionClassMetadata(
      DetectionClassDecision.pending,
      DetectionClassCategory.mobility,
    ),
    'sports ball': DetectionClassMetadata(
      DetectionClassDecision.pending,
      DetectionClassCategory.contextual,
    ),
    'kite': DetectionClassMetadata(
      DetectionClassDecision.ignore,
      DetectionClassCategory.ignore,
    ),
    'baseball bat': DetectionClassMetadata(
      DetectionClassDecision.pending,
      DetectionClassCategory.potentialHazard,
    ),
    'baseball glove': DetectionClassMetadata(
      DetectionClassDecision.ignore,
      DetectionClassCategory.ignore,
    ),
    'skateboard': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.mobility,
    ),
    'surfboard': DetectionClassMetadata(
      DetectionClassDecision.pending,
      DetectionClassCategory.contextual,
    ),
    'tennis racket': DetectionClassMetadata(
      DetectionClassDecision.ignore,
      DetectionClassCategory.ignore,
    ),
    'bottle': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.everydayObject,
    ),
    'wine glass': DetectionClassMetadata(
      DetectionClassDecision.pending,
      DetectionClassCategory.everydayObject,
    ),
    'cup': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.everydayObject,
    ),
    'fork': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.everydayObject,
    ),
    'knife': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.potentialHazard,
    ),
    'spoon': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.everydayObject,
    ),
    'bowl': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.everydayObject,
    ),
    'banana': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.contextual,
    ),
    'apple': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.contextual,
    ),
    'sandwich': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.contextual,
    ),
    'orange': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.contextual,
    ),
    'broccoli': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.contextual,
    ),
    'carrot': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.contextual,
    ),
    'hot dog': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.contextual,
    ),
    'pizza': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.contextual,
    ),
    'donut': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.contextual,
    ),
    'cake': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.contextual,
    ),
    'chair': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.mobility,
    ),
    'couch': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.mobility,
    ),
    'potted plant': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.mobility,
    ),
    'bed': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.everydayObject,
    ),
    'dining table': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.mobility,
    ),
    'toilet': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.everydayObject,
    ),
    'tv': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.everydayObject,
    ),
    'laptop': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.everydayObject,
    ),
    'mouse': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.everydayObject,
    ),
    'remote': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.everydayObject,
    ),
    'keyboard': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.everydayObject,
    ),
    'cell phone': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.everydayObject,
    ),
    'microwave': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.everydayObject,
    ),
    'oven': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.everydayObject,
    ),
    'toaster': DetectionClassMetadata(
      DetectionClassDecision.pending,
      DetectionClassCategory.everydayObject,
    ),
    'sink': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.everydayObject,
    ),
    'refrigerator': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.everydayObject,
    ),
    'book': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.everydayObject,
    ),
    'clock': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.everydayObject,
    ),
    'vase': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.everydayObject,
    ),
    'scissors': DetectionClassMetadata(
      DetectionClassDecision.keep,
      DetectionClassCategory.potentialHazard,
    ),
    'teddy bear': DetectionClassMetadata(
      DetectionClassDecision.pending,
      DetectionClassCategory.contextual,
    ),
    'hair drier': DetectionClassMetadata(
      DetectionClassDecision.pending,
      DetectionClassCategory.everydayObject,
    ),
    'toothbrush': DetectionClassMetadata(
      DetectionClassDecision.pending,
      DetectionClassCategory.everydayObject,
    ),
  };
}
