/// Guía breve del protocolo `navi_fusion_human_5level` (v1 y v2 comparten
/// escala y targets; v2 solo añade `evidence_consulted`) para el anotador.
/// Es texto de ayuda: no calcula ni sugiere valores.
library;

const guideRelevanceQuestion =
    'RELEVANCIA: ¿qué tan útil o importante sería comunicarle esta '
    'información a la persona, para lo que está haciendo?';

const guideUrgencyQuestion =
    'URGENCIA: ¿qué tan pronto debería comunicarse? (cuánto pierde valor si '
    'espera)';

const guideIndependence =
    'Son juicios distintos: algo puede ser muy relevante y poco urgente '
    '(una banca a unos diez pasos al frente: relevancia alta, urgencia baja o '
    'media), o urgente por poco tiempo.';

const guideZeroRule =
    '0.00 es un juicio humano real: viste la situación y no hay nada que '
    'valga la pena comunicar en ese canal. No significa «no sé», «sensor '
    'ausente», «no evaluado» ni «error». Si no sabes, deja el target sin '
    'evaluar y guarda PENDING o EXCLUDED con su motivo.';

const guideNoShortcuts =
    'Juzga lo que ocurría, no lo que dijo la app: no copies los avisos ni '
    'los niveles de la app, ni conviertas la evidencia en un valor. «Máxima» '
    'es la prioridad más alta de comunicación, no una certificación de '
    'riesgo físico.';

class GuideLevel {
  const GuideLevel(this.value, this.name, this.relevance, this.urgency);
  final double value;
  final String name, relevance, urgency;
}

const guideLevels = <GuideLevel>[
  GuideLevel(
    0,
    'ninguna',
    'No hay nada útil que comunicar en este canal.',
    'No hace falta decirlo; puede no decirse nunca.',
  ),
  GuideLevel(
    .25,
    'baja',
    'Contexto incidental: no cambia lo que la persona hace.',
    'Puede esperar a una pausa larga sin perder valor.',
  ),
  GuideLevel(
    .5,
    'media',
    'Ayuda a entender el entorno o la tarea.',
    'Conviene decirlo en la próxima oportunidad natural (segundos).',
  ),
  GuideLevel(
    .75,
    'alta',
    'Importante para lo que la persona hace ahora.',
    'Pronto: antes que la información que puede esperar.',
  ),
  GuideLevel(
    1,
    'máxima',
    'Imprescindible: sin esto la persona no puede seguir bien.',
    'De inmediato, aunque interrumpa lo demás.',
  ),
];

class GuideChannel {
  const GuideChannel(this.title, this.targets, this.covers, this.examples);
  final String title, covers;
  final List<String> targets;

  /// Un ejemplo por nivel, en el orden de [guideLevels].
  final List<String> examples;
}

const guideChannels = <GuideChannel>[
  GuideChannel(
    'Objetos',
    ['object_relevance', 'object_urgency'],
    'Personas, vehículos, bicicletas, animales, muebles y objetos.',
    [
      'Pasillo sin nadie ni nada en el camino.',
      'Una silla junto a la pared, fuera del camino.',
      'Una persona camina a un lado, en el mismo sentido.',
      'Una silla o una bicicleta en el camino, a varios pasos.',
      'Una persona o un vehículo se acerca de frente, muy cerca.',
    ],
  ),
  GuideChannel(
    'Entorno',
    ['environment_relevance', 'environment_urgency'],
    'Paredes, puertas, piso, andén, calzada, escaleras, barandas.',
    [
      'Pasillo recto, sin cambios.',
      'Una pared a un lado que no cambia el camino.',
      'El piso pasa a andén, o hay una puerta a un lado.',
      'Escaleras adelante a varios pasos, o el andén se acaba.',
      'Un borde, un escalón o la calzada justo al frente.',
    ],
  ),
  GuideChannel(
    'Navegación',
    ['navigation_relevance', 'navigation_urgency'],
    'Ruta, maniobras y orientación (sin evaluar el destino en sí).',
    [
      'Sin ruta activa, o la ruta no tiene nada que decir.',
      'La ruta sigue recto: solo un recordatorio.',
      'Una maniobra próxima, pero no inmediata.',
      'Un giro en la próxima esquina.',
      'Hay que girar ahora, o la persona se salió de la ruta.',
    ],
  ),
];
