import 'dart:collection';

import '../../models/detected_object.dart';
import '../hazard/hazard_scorer.dart';
import 'scene_state.dart';

/// Cuántas cajas se dibujan como máximo sobre la cámara.
const maxVisibleDetections = 3;

/// Qué detecciones se **dibujan** (solo visual): como máximo [limit], primero
/// las de riesgo (peligro, luego precaución), después los semáforos y luego
/// las más cercanas (las que ocupan más del cuadro). Empates: más confianza y
/// después el orden de YOLO. Determinista y sin pesos ni ML.
///
/// No cambia la escena: [SceneState] conserva todas las detecciones para
/// preguntar, decidir qué decir y el modo investigación.
List<DetectedObject> visibleDetections(
  SceneState scene, {
  int limit = maxVisibleDetections,
}) {
  final objects = scene.objects;
  if (objects.length <= limit) return List.unmodifiable(objects);
  final levels = LinkedHashMap<DetectedObject, HazardLevel>.identity();
  final mobility = scene.mobility;
  if (mobility != null) {
    final byTrack = <int, HazardLevel>{
      for (final assessment in scene.assessments)
        assessment.trackId: ?assessment.level,
    };
    for (final tracked in mobility.objects) {
      final level = byTrack[tracked.track.trackId];
      if (level != null) levels[tracked.object] = level;
    }
  }
  int rank(DetectedObject object) => switch (levels[object]) {
    HazardLevel.danger => 0,
    HazardLevel.caution => 1,
    _ when object.label == 'traffic light' => 2,
    _ => 3,
  };
  final ranked = [for (var i = 0; i < objects.length; i++) (i, objects[i])]
    ..sort((a, b) {
      final byRank = rank(a.$2).compareTo(rank(b.$2));
      if (byRank != 0) return byRank;
      final byArea = b.$2.relativeArea.compareTo(a.$2.relativeArea);
      if (byArea != 0) return byArea;
      final byConfidence = b.$2.confidence.compareTo(a.$2.confidence);
      if (byConfidence != 0) return byConfidence;
      return a.$1.compareTo(b.$1);
    });
  return List.unmodifiable([
    for (final (_, object) in ranked.take(limit)) object,
  ]);
}
