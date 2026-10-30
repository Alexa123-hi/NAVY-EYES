/// Escenarios predefinidos del piloto: llenan `scenario_id` con numeración
/// consecutiva y el grupo de escenarios correlacionados. Son solo una ayuda:
/// los dos campos se pueden editar a mano. La misma tabla la usa
/// `tool/navi_dataset/pilot.py`.
class ResearchScenario {
  const ResearchScenario(
    this.label,
    this.prefix,
    this.group, {
    this.captureSeconds,
  });
  final String label, prefix, group;

  /// Duración sugerida del temporizador; null = la de siempre.
  final int? captureSeconds;
}

/// Grupo de las sesiones que nunca entran al dataset.
const noDatasetGroup = 'no_dataset';

const researchScenarios = <ResearchScenario>[
  ResearchScenario('Corredor', 'corredor', 'group_001'),
  ResearchScenario('Puerta', 'puerta', 'group_002'),
  ResearchScenario('Escaleras', 'escaleras', 'group_003'),
  ResearchScenario('Andén con obstáculos', 'anden_obstaculos', 'group_004'),
  ResearchScenario('Andén con navegación', 'anden_navegacion', 'group_005'),
  ResearchScenario('Cruce', 'cruce', 'group_006'),
  ResearchScenario('Parqueadero', 'parqueadero', 'group_007'),
  ResearchScenario('Espacio abierto', 'abierto', 'group_008'),
  ResearchScenario(
    'Prueba de frecuencia',
    'prueba_frecuencia',
    noDatasetGroup,
    captureSeconds: 120,
  ),
];

/// El siguiente `prefijo_NN` que no choca con [existing] (siempre después del
/// mayor, aunque falten números intermedios).
String nextScenarioId(String prefix, Iterable<String> existing) {
  final pattern = RegExp('^${RegExp.escape(prefix)}_([0-9]+)\$');
  var highest = 0;
  for (final id in existing) {
    final match = pattern.firstMatch(id);
    if (match != null) {
      final n = int.parse(match.group(1)!);
      if (n > highest) highest = n;
    }
  }
  return '${prefix}_${(highest + 1).toString().padLeft(2, '0')}';
}
