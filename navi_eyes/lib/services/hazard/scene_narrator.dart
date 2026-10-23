import '../../localization/detection_labels_es.dart';
import '../../models/detected_object.dart';
import '../mobility/mobility_perception.dart';
import 'hazard_scorer.dart';

class SceneNarratorConfig {
  const SceneNarratorConfig({
    this.minimumInterval = const Duration(seconds: 4),
    this.repeatAfter = const Duration(seconds: 15),
    this.maxItems = 4,
    this.nearProximity = 0.6,
  });

  /// Silencio mínimo entre dos narraciones (o tras un aviso).
  final Duration minimumInterval;

  /// Si la escena no cambia, se vuelve a contar pasado este tiempo.
  final Duration repeatAfter;

  /// Grupos (clase + lado) como máximo por frase, para que sea breve.
  final int maxItems;

  /// Proximidad relativa a partir de la que se añade «cerca».
  final double nearProximity;
}

/// Cuenta de forma continua lo que hay delante: «Al frente: persona cerca.
/// A tu izquierda: 2 sillas.»
///
/// - Solo objetos confirmados por el tracker (no lo que aparece un instante).
/// - Omite objetos pequeños (tazas, celulares…) que no afectan a la marcha.
/// - Habla cuando la escena cambia y, si no cambia, cada [repeatAfter].
/// - Con la escena vacía calla: nunca dice que el camino está libre.
class SceneNarrator {
  SceneNarrator([this.config = const SceneNarratorConfig()]);

  final SceneNarratorConfig config;
  String? _lastSignature;
  DateTime? _lastSpoken;

  void reset() {
    _lastSignature = null;
    _lastSpoken = null;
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
    final last = _lastSpoken;
    if (last != null && now.difference(last) < config.minimumInterval) {
      return null;
    }

    final groups = <String, _Group>{};
    for (var i = 0; i < assessments.length; i++) {
      final a = assessments[i];
      if (a.status != HazardStatus.evaluated ||
          a.classGroup == HazardClassGroup.smallObject) {
        continue;
      }
      final object = snapshot.objects[i];
      final zone = object.object.horizontalPosition;
      final group = groups.putIfAbsent(
        '${object.object.label}|${zone.name}',
        () => _Group(object.object.label, zone),
      );
      group.count++;
      group.score = (a.score ?? 0) > group.score ? (a.score ?? 0) : group.score;
      final proximity = object.proximity.proximity;
      if (object.proximity.isValid &&
          proximity != null &&
          proximity >= config.nearProximity) {
        group.near = true;
      }
    }
    if (groups.isEmpty) {
      _lastSignature = null;
      return null;
    }

    final selected = groups.values.toList()
      ..sort((a, b) {
        final byZone = _zoneOrder(a.zone).compareTo(_zoneOrder(b.zone));
        return byZone != 0 ? byZone : b.score.compareTo(a.score);
      });
    final items = selected.take(config.maxItems).toList();
    final signature = ([
      for (final g in items) '${g.label}|${g.zone.name}|${g.count}',
    ]..sort()).join(';');
    final unchanged = signature == _lastSignature;
    if (unchanged &&
        last != null &&
        now.difference(last) < config.repeatAfter) {
      return null;
    }
    _lastSignature = signature;
    _lastSpoken = now;
    return _describeScene(items);
  }
}

class _Group {
  _Group(this.label, this.zone);
  final String label;
  final HorizontalPosition zone;
  int count = 0;
  double score = 0;
  bool near = false;
}

int _zoneOrder(HorizontalPosition zone) => switch (zone) {
  HorizontalPosition.center => 0,
  HorizontalPosition.left => 1,
  HorizontalPosition.right => 2,
};

String _describeScene(List<_Group> items) {
  final sentences = <String>[];
  for (final zone in [
    HorizontalPosition.center,
    HorizontalPosition.left,
    HorizontalPosition.right,
  ]) {
    final parts = [
      for (final g in items)
        if (g.zone == zone)
          '${g.count > 1 ? '${g.count} ${_plural(spanishLabel(g.label))}' : spanishLabel(g.label).toLowerCase()}'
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
