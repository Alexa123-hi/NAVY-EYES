import '../fusion/fusion_record.dart';
import '../fusion/fusion_timeline.dart';
import 'research_note.dart';
import 'research_time.dart';

/// Evidencia de apoyo para que una persona entienda qué pasaba en un
/// intervalo: se lee de las filas ya guardadas en `capture.jsonl` (sus
/// features, máscaras y estados) y de las notas humanas. No se guarda en
/// ningún archivo, no propone targets ni reutiliza P0–P3: describe lo
/// registrado, con tiempos relativos, y el humano decide.
///
/// Solo usa datos que la captura ya contiene: sin imágenes, audio,
/// coordenadas, destino ni ruta.
const evidenceDisclaimer =
    'Evidencia de apoyo, no una etiqueta. Describe lo que registraron los '
    'modelos y las notas humanas; puede estar incompleta o equivocada.';

const _groupNames = [
  'persona',
  'vehículo motorizado',
  'bicicleta o patineta',
  'animal',
  'mueble u objeto fijo grande',
  'objeto de mano',
  'señal de pare',
  'objeto cortante o bate',
  'otro objeto',
];
const _segmentationNames = [
  'pared',
  'piso',
  'calzada',
  'andén',
  'puerta',
  'cerca',
  'baranda',
  'escaleras',
  'escalera (tramo)',
  'pasamanos',
  'escalera eléctrica',
];
const _regions = ['izquierda', 'frente', 'derecha'];
const _directions = [
  'recto',
  'ligeramente a la izquierda',
  'a la izquierda',
  'ligeramente a la derecha',
  'a la derecha',
  'detrás',
];
const _sourceNames = [
  'YOLO',
  'Color',
  'Depth',
  'SegFormer',
  'GPS',
  'Navegación',
];

/// Masa mínima de una clase de SegFormer en una región para mencionarla.
const evidenceSegmentationMinimumMass = 0.05;

class ObjectEvidence {
  const ObjectEvidence({
    required this.group,
    required this.count,
    required this.saturated,
    required this.regions,
  });
  final String group;

  /// Conteo registrado (la feature satura en 5: [saturated] indica «5 o más»).
  final int count;
  final bool saturated;
  final List<String> regions;

  String get describe =>
      '$group ×${saturated ? '5+' : count}'
      '${regions.isEmpty ? '' : ' (${regions.join(', ')})'}';

  Map<String, Object?> toJson() => {
    'group': group,
    'count': count,
    'saturated': saturated,
    'regions': regions,
  };
}

class RecordEvidence {
  const RecordEvidence({
    required this.recordId,
    required this.relativeUs,
    required this.statuses,
    required this.objects,
    required this.referenceLabel,
    required this.referenceRegion,
    required this.depth,
    required this.surfaces,
    required this.destinationConfigured,
    required this.routeAvailable,
    required this.navigationActive,
    required this.gpsUsable,
    required this.direction,
    required this.nextManeuverMeters,
  });

  final String recordId;
  final int relativeUs;

  /// Estado de cada fuente (NOT_RUN … OK_DATA), en el orden del contrato.
  final Map<String, String> statuses;
  final List<ObjectEvidence> objects;
  final String? referenceLabel, referenceRegion;

  /// Proximidad relativa izquierda/frente/derecha (0–1, no metros).
  final List<double>? depth;

  /// Clases de SegFormer con masa apreciable, con sus regiones.
  final Map<String, List<String>> surfaces;

  /// Banderas de navegación (null: no observadas). Nunca el destino.
  final bool? destinationConfigured, routeAvailable, navigationActive;
  final bool? gpsUsable;
  final String? direction;

  /// Distancia aproximada a la próxima maniobra (decenas de metros).
  final int? nextManeuverMeters;

  String get time => formatSessionTime(relativeUs);

  Map<String, Object?> toJson() => {
    'record_id': recordId,
    'relative_us': relativeUs,
    'statuses': statuses,
    'objects': [for (final o in objects) o.toJson()],
    'reference_label': referenceLabel,
    'reference_region': referenceRegion,
    'depth_relative_proximity': depth,
    'surfaces': surfaces,
    'destination_configured': destinationConfigured,
    'route_available': routeAvailable,
    'navigation_active': navigationActive,
    'gps_usable': gpsUsable,
    'direction': direction,
    'next_maneuver_m_approx': nextManeuverMeters,
  };
}

/// Un cambio entre dos filas consecutivas («aparece persona (frente)»).
class EvidenceChange {
  const EvidenceChange(this.relativeUs, this.description);
  final int relativeUs;
  final String description;
  String get time => formatSessionTime(relativeUs);
  Map<String, Object?> toJson() => {
    'relative_us': relativeUs,
    'description': description,
  };
}

class SegmentEvidence {
  const SegmentEvidence({
    required this.startRelativeUs,
    required this.endRelativeUs,
    required this.records,
    required this.changes,
    required this.notes,
    required this.okFraction,
  });

  /// `[inicio, fin)` relativos al inicio de la sesión.
  final int startRelativeUs, endRelativeUs;
  final List<RecordEvidence> records;
  final List<EvidenceChange> changes;

  /// Notas humanas vigentes dentro del intervalo.
  final List<ResearchNote> notes;

  /// Fracción de filas con cada fuente en OK_DATA u OK_EMPTY.
  final Map<String, double> okFraction;

  Map<String, Object?> toJson() => {
    'start_relative_us': startRelativeUs,
    'end_relative_us_exclusive': endRelativeUs,
    'record_count': records.length,
    'ok_fraction': okFraction,
    'records': [for (final r in records) r.toJson()],
    'changes': [for (final c in changes) c.toJson()],
    'notes': [
      for (final n in notes)
        {'note_id': n.noteId, 'at_monotonic_us': n.atUs, 'text': n.text},
    ],
  };
}

RecordEvidence recordEvidence(FusionRecord record, SessionWindow window) {
  final v = record.vector;
  final f = v.features, m = v.masks;
  final statuses = <String, String>{
    for (var c = 0; c < 6; c++)
      _sourceNames[c]:
          fusionStatusNames[v.states.sublist(c * 7, c * 7 + 7).indexOf(1)],
  };
  final saturatedGroups = {
    ...((v.metadata[0]['saturated_groups'] as List?) ?? const []).cast<int>(),
  };
  final objects = <ObjectEvidence>[
    for (var g = 0; g < 9; g++)
      if (m[g * 5] == 1 && f[g * 5] > 0)
        ObjectEvidence(
          group: _groupNames[g],
          count: (f[g * 5] * 5).round(),
          saturated: saturatedGroups.contains(g),
          regions: [
            for (var r = 0; r < 3; r++)
              if (m[g * 5 + 2 + r] == 1 && f[g * 5 + 2 + r] > 0) _regions[r],
          ],
        ),
  ];
  String? referenceRegion;
  if (m[54] == 1) {
    referenceRegion = f[54] < 1 / 3
        ? _regions[0]
        : f[54] < 2 / 3
        ? _regions[1]
        : _regions[2];
  }
  final depthKnown = m[75] == 1 && m[76] == 1 && m[77] == 1;
  final surfaces = <String, List<String>>{
    for (var k = 0; k < 11; k++)
      if ([
            for (var r = 0; r < 3; r++)
              if (m[79 + k * 3 + r] == 1 &&
                  f[79 + k * 3 + r] >= evidenceSegmentationMinimumMass)
                _regions[r],
          ]
          case final regions when regions.isNotEmpty)
        _segmentationNames[k]: regions,
  };
  bool? flag(int i) => m[i] == 1 ? f[i] == 1 : null;
  String? direction;
  for (var k = 0; k < 6; k++) {
    if (m[122 + k] == 1 && f[122 + k] == 1) direction = _directions[k];
  }
  return RecordEvidence(
    recordId: record.recordId,
    relativeUs: window.toRelative(record.decisionUs),
    statuses: Map.unmodifiable(statuses),
    objects: List.unmodifiable(objects),
    referenceLabel: record.vector.reference?['label'] as String?,
    referenceRegion: referenceRegion,
    depth: depthKnown
        ? List.unmodifiable([
            for (final i in [75, 76, 77]) (f[i] * 100).round() / 100,
          ])
        : null,
    surfaces: Map.unmodifiable(surfaces),
    destinationConfigured: flag(115),
    routeAvailable: flag(116),
    navigationActive: flag(117),
    gpsUsable: flag(112),
    direction: direction,
    nextManeuverMeters: m[120] == 1 ? (f[120] * 50).round() * 10 : null,
  );
}

Set<String> _objectKeys(RecordEvidence r) => {
  for (final o in r.objects)
    for (final region in o.regions.isEmpty ? const [''] : o.regions)
      region.isEmpty ? o.group : '${o.group} ($region)',
};

Set<String> _surfaceKeys(RecordEvidence r) => {
  for (final e in r.surfaces.entries)
    if (e.value.contains('frente')) '${e.key} al frente',
};

String _yesNo(bool? v) => v == null ? 'sin dato' : (v ? 'sí' : 'no');

/// Lo que cambió entre dos filas consecutivas, en frases neutras.
List<String> describeChanges(RecordEvidence before, RecordEvidence after) {
  final changes = <String>[];
  for (final source in after.statuses.keys) {
    final a = before.statuses[source], b = after.statuses[source];
    if (a != b) changes.add('$source: $a → $b');
  }
  final oldObjects = _objectKeys(before), newObjects = _objectKeys(after);
  for (final k in newObjects.difference(oldObjects).toList()..sort()) {
    changes.add('aparece $k');
  }
  for (final k in oldObjects.difference(newObjects).toList()..sort()) {
    changes.add('deja de verse $k');
  }
  final oldSurfaces = _surfaceKeys(before), newSurfaces = _surfaceKeys(after);
  for (final k in newSurfaces.difference(oldSurfaces).toList()..sort()) {
    changes.add('aparece $k');
  }
  for (final k in oldSurfaces.difference(newSurfaces).toList()..sort()) {
    changes.add('deja de verse $k');
  }
  if (before.navigationActive != after.navigationActive) {
    changes.add('navegación activa: ${_yesNo(after.navigationActive)}');
  }
  if (before.routeAvailable != after.routeAvailable) {
    changes.add('ruta disponible: ${_yesNo(after.routeAvailable)}');
  }
  if (before.gpsUsable != after.gpsUsable) {
    changes.add('GPS utilizable: ${_yesNo(after.gpsUsable)}');
  }
  if (before.direction != after.direction && after.direction != null) {
    changes.add('dirección del siguiente punto: ${after.direction}');
  }
  return changes;
}

/// Evidencia de `[startUs, endUs)`: exactamente las filas cuyo
/// `decision_monotonic_us` cae en el intervalo (la misma regla que el
/// segmento) y las notas vigentes dentro de él.
SegmentEvidence buildSegmentEvidence({
  required List<FusionRecord> records,
  required SessionWindow window,
  required int startUs,
  required int endUs,
  List<ResearchNote> notes = const [],
}) {
  if (startUs >= endUs) {
    throw const SegmentWindowException(SegmentWindowError.startNotBeforeEnd);
  }
  if (startUs < window.startedUs || endUs > window.exclusiveEndUs) {
    throw const SegmentWindowException(SegmentWindowError.outsideSession);
  }
  final selected = [
    for (final r in records)
      if (startUs <= r.decisionUs && r.decisionUs < endUs)
        recordEvidence(r, window),
  ];
  final changes = <EvidenceChange>[
    for (var i = 1; i < selected.length; i++)
      for (final d in describeChanges(selected[i - 1], selected[i]))
        EvidenceChange(selected[i].relativeUs, d),
  ];
  final ok = <String, double>{
    for (final source in _sourceNames)
      source: selected.isEmpty
          ? 0
          : selected
                    .where(
                      (r) => const [
                        'OK_DATA',
                        'OK_EMPTY',
                      ].contains(r.statuses[source]),
                    )
                    .length /
                selected.length,
  };
  return SegmentEvidence(
    startRelativeUs: window.toRelative(startUs),
    endRelativeUs: endUs - window.startedUs,
    records: List.unmodifiable(selected),
    changes: List.unmodifiable(changes),
    notes: List.unmodifiable([
      for (final n in currentNotes(notes))
        if (startUs <= n.atUs && n.atUs < endUs) n,
    ]),
    okFraction: Map.unmodifiable(ok),
  );
}
