import '../../localization/detection_labels_es.dart';
import '../../models/detected_object.dart';
import '../mobility/mobility_perception.dart';
import '../mobility/scene_layout.dart';
import 'hazard_scorer.dart';

class SceneNarratorConfig {
  const SceneNarratorConfig({
    this.minimumInterval = const Duration(seconds: 4),
    this.repeatAfter = const Duration(seconds: 15),
    this.maxItemsPerZone = 3,
    this.maxItems = 7,
    this.nearProximity = 0.6,
  });

  /// Silencio mínimo entre dos narraciones (o tras un aviso).
  final Duration minimumInterval;

  /// Si la escena no cambia, se vuelve a contar pasado este tiempo.
  final Duration repeatAfter;

  /// Elementos por lado y en total, para que la frase sea breve.
  final int maxItemsPerZone;
  final int maxItems;

  /// Proximidad relativa a partir de la que se añade «cerca».
  final double nearProximity;
}

/// Fracción mínima de un tercio de la imagen para nombrar una referencia de
/// SegFormer. La pared solo se nombra al frente y si domina la vista.
const narratorLandmarkFractions = <String, double>{
  'wall': 0.45,
  'door': 0.08,
  'windowpane': 0.08,
  'desk': 0.1,
  'table': 0.1,
  'cabinet': 0.1,
  'wardrobe': 0.1,
  'chest of drawers': 0.1,
  'shelf': 0.1,
  'bookcase': 0.1,
  'counter': 0.1,
  'stairs': 0.08,
  'stairway': 0.08,
  'step': 0.08,
  'escalator': 0.08,
  'railing': 0.08,
  'column': 0.06,
  'pole': 0.04,
  'streetlight': 0.04,
  'tree': 0.08,
  'ashcan': 0.05,
  'road': 0.25,
};

/// Cuenta de forma continua lo que hay delante: «Al frente: escritorio y
/// computador portátil. A tu izquierda: silla y puerta.»
///
/// - Objetos YOLO confirmados por el tracker que importan para moverse
///   ([isMobilityRelevant]); los pequeños (un portátil, una taza) solo se
///   dicen si la persona pregunta qué hay.
/// - Muebles y referencias de SegFormer (escritorio, armario, puerta,
///   ventana, escaleras, postes…) presentes en dos observaciones seguidas.
/// - Habla cuando la escena cambia y, si no cambia, cada [repeatAfter].
/// - Con la escena vacía o la cámara tapada calla: nunca dice que el camino
///   está libre.
class SceneNarrator {
  SceneNarrator([this.config = const SceneNarratorConfig()]);

  final SceneNarratorConfig config;
  String? _lastSignature;
  DateTime? _lastSpoken;
  DateTime? _lastLayoutObservation;
  Set<String> _previousLandmarks = {};
  Set<String> _stableLandmarks = {};

  void reset() {
    _lastSignature = null;
    _lastSpoken = null;
    _lastLayoutObservation = null;
    _previousLandmarks = {};
    _stableLandmarks = {};
  }

  /// Otra frase (un aviso) acaba de sonar: la narración espera su turno.
  void markSpoken(DateTime now) => _lastSpoken = now;

  String? evaluate({
    required MobilitySnapshot snapshot,
    required List<HazardAssessment> assessments,
    required DateTime now,
  }) {
    if (assessments.length != snapshot.objects.length) {
      throw ArgumentError('Evaluaciones no alineadas con el snapshot');
    }
    _updateLandmarks(snapshot.layout);
    if (snapshot.exposure?.isBlocked() ?? false) return null;
    final last = _lastSpoken;
    if (last != null && now.difference(last) < config.minimumInterval) {
      return null;
    }

    final groups = <String, _Item>{};
    for (var i = 0; i < assessments.length; i++) {
      final a = assessments[i];
      if (a.status != HazardStatus.evaluated) continue;
      final object = snapshot.objects[i];
      // Solo lo que importa para moverse; lo demás, si lo preguntan.
      if (!isMobilityRelevant(object.object.label)) continue;
      final proximity = object.proximity.proximity;
      final near =
          object.proximity.isValid &&
          proximity != null &&
          proximity >= config.nearProximity;
      // P3 (muebles de interiores): solo si está en el camino y cerca.
      if (indoorObjects.contains(object.object.label) &&
          !(near && (object.corridor.contactInCorridor ?? false))) {
        continue;
      }
      // Personas, animales y vehículos a un lado: solo si preguntan qué hay.
      if (onlyWhenInPath(object.object.label) && !inWalkingPath(object)) {
        continue;
      }
      final zone = object.object.horizontalPosition;
      final name = spokenObjectName(object.object, snapshot.layout);
      final item = groups.putIfAbsent(
        '$name|${zone.name}',
        () => _Item(name, zone, a.classWeight),
      );
      item.count++;
      if (near) item.near = true;
    }
    for (final key in _stableLandmarks) {
      final [name, zoneName] = key.split('|');
      final zone = HorizontalPosition.values.byName(zoneName);
      final spoken = spanishSegmentationLabel(name);
      // No repetir lo que YOLO ya nombró en ese lado.
      if (groups.containsKey('$spoken|${zone.name}')) continue;
      groups['$spoken|${zone.name}'] = _Item(spoken, zone, 0.5)..count = 1;
    }
    if (groups.isEmpty) {
      _lastSignature = null;
      return null;
    }

    final items = <_Item>[];
    for (final zone in _zoneOrder) {
      final inZone = groups.values.where((g) => g.zone == zone).toList()
        ..sort((a, b) => b.weight.compareTo(a.weight));
      items.addAll(inZone.take(config.maxItemsPerZone));
    }
    final selected = items.take(config.maxItems).toList();
    final signature = ([
      for (final g in selected) '${g.name}|${g.zone.name}|${g.count}',
    ]..sort()).join(';');
    if (signature == _lastSignature &&
        last != null &&
        now.difference(last) < config.repeatAfter) {
      return null;
    }
    _lastSignature = signature;
    _lastSpoken = now;
    return _describe(selected);
  }

  /// Referencias presentes en la observación actual y en la anterior.
  void _updateLandmarks(SceneLayout layout) {
    final observedAt = layout.observedAt;
    if (!layout.isValid || observedAt == null) {
      _previousLandmarks = {};
      _stableLandmarks = {};
      _lastLayoutObservation = null;
      return;
    }
    if (observedAt == _lastLayoutObservation) return;
    _lastLayoutObservation = observedAt;
    final current = <String>{
      for (final zone in HorizontalPosition.values)
        for (final entry in narratorLandmarkFractions.entries)
          if ((entry.key != 'wall' || zone == HorizontalPosition.center) &&
              layout.fraction(zone, entry.key) >= entry.value)
            '${entry.key}|${zone.name}',
    };
    _stableLandmarks = current.intersection(_previousLandmarks);
    _previousLandmarks = current;
  }
}

class _Item {
  _Item(this.name, this.zone, this.weight);
  final String name;
  final HorizontalPosition zone;
  final double weight;
  int count = 0;
  bool near = false;
}

const _zoneOrder = [
  HorizontalPosition.center,
  HorizontalPosition.left,
  HorizontalPosition.right,
];

String _describe(List<_Item> items) {
  final sentences = <String>[];
  for (final zone in _zoneOrder) {
    final parts = [
      for (final g in items)
        if (g.zone == zone)
          '${g.count > 1 ? '${g.count} ${_plural(g.name)}' : g.name}'
              '${g.near ? ' cerca' : ''}',
    ];
    if (parts.isEmpty) continue;
    final where = switch (zone) {
      HorizontalPosition.center => 'Al frente',
      HorizontalPosition.left => 'A tu izquierda',
      HorizontalPosition.right => 'A tu derecha',
    };
    final list = parts.length == 1
        ? parts.single
        : '${parts.sublist(0, parts.length - 1).join(', ')} y ${parts.last}';
    sentences.add('$where: $list.');
  }
  return sentences.join(' ');
}

/// Plural de la primera palabra: «planta en maceta» → «plantas en maceta».
String _plural(String label) {
  final words = label.toLowerCase().split(' ');
  final word = words.first;
  words[0] = word.endsWith('ión')
      ? '${word.substring(0, word.length - 3)}iones'
      : word.endsWith('ús')
      ? '${word.substring(0, word.length - 2)}uses'
      : RegExp(r'[aeiouáéó]$').hasMatch(word)
      ? '${word}s'
      : '${word}es';
  return words.join(' ');
}
