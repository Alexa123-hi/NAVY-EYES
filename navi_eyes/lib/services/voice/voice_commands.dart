import 'object_words.dart';
import 'wake_word.dart';

/// Órdenes de voz que entiende NAVI-EYES.
enum VoiceIntent {
  /// «Llévame a la biblioteca» → [VoiceCommand.place] = «la biblioteca».
  navigateTo,
  openNavigation,
  startNavigation,
  stopNavigation,
  remaining,
  repeat,
  muteGuidance,
  unmuteGuidance,

  /// «Silencia los avisos» / «activa los avisos»: avisos y narración de la
  /// cámara (Explorar entorno o la cámara durante la navegación).
  muteAlerts,
  unmuteAlerts,

  /// «Para», «espera», «cállate»: que deje de hablar (sin otra orden).
  hush,

  /// «¿Está lloviendo?», «¿qué clima hace?» (clima real de Open-Meteo).
  weather,

  /// «¿Qué hora es?»: con el reloj del teléfono, al instante y sin Internet.
  time,

  /// «¿Qué día es hoy?», «¿qué fecha es?»: también con el reloj del teléfono.
  date,

  /// «Enciende la linterna», «apaga el flash»: la luz de la cámara (solo de
  /// noche se enciende).
  torchOn,
  torchOff,

  /// Escucha continua: «deja de escuchar» / «escucha siempre».
  stopHandsFree,
  startHandsFree,
  whereAmI,

  /// «Activa la ubicación»: abre el aviso de Android para encenderla.
  enableLocation,
  whichScreen,
  openCamera,
  describe,

  /// «¿Hay una persona en frente?», «¿ves alguna silla?»: si la cámara ve
  /// esa cosa y dónde ([VoiceCommand.object]).
  findObject,

  /// «¿Cómo está el semáforo?», «¿puedo cruzar?»: el color del semáforo que
  /// ve la cámara y qué hacer.
  trafficLight,

  /// «Lee el texto», «léeme el texto», «lee esto», «¿qué dice ahí?»: leer en
  /// voz alta el texto que ve la cámara (OCR bajo demanda).
  readText,

  /// «Modo oscuro», «modo claro», «cambia el tema»: el tema de la app.
  darkTheme,
  lightTheme,
  toggleTheme,
  back,
  home,
  help,

  /// Respuestas a una pregunta del asistente.
  yes,
  no,
  next,

  /// «La segunda», «opción 3» → [VoiceCommand.index] (desde 1).
  choose,
  cancel,

  /// Conversación o pregunta general; la respuesta viene en
  /// [VoiceCommand.reply] (solo la produce Gemini).
  chat,
  unknown,
}

class VoiceCommand {
  const VoiceCommand(
    this.intent,
    this.raw, {
    this.place,
    this.index,
    this.reply,
    this.object,
  });

  final VoiceIntent intent;

  /// Lo que se escuchó, tal cual.
  final String raw;

  /// Destino pedido en [VoiceIntent.navigateTo].
  final String? place;

  /// Opción elegida en [VoiceIntent.choose], empezando en 1.
  final int? index;

  /// Respuesta libre de Gemini para [VoiceIntent.chat] (o al no entender).
  final String? reply;

  /// Lo que se busca con [VoiceIntent.findObject], tal como se dijo
  /// («persona», «sillas»).
  final String? object;

  bool get isReply => const {
    VoiceIntent.yes,
    VoiceIntent.no,
    VoiceIntent.next,
    VoiceIntent.choose,
    VoiceIntent.cancel,
  }.contains(intent);

  @override
  String toString() =>
      'VoiceCommand($intent${place != null ? ', $place' : ''}'
      '${index != null ? ', $index' : ''}'
      '${object != null ? ', $object' : ''})';
}

/// Convierte la frase reconocida en una [VoiceCommand].
///
/// Las reglas se prueban en orden: primero las frases más específicas
/// («¿en qué pantalla estoy?» antes que «¿dónde estoy?»).
VoiceCommand parseVoiceCommand(String heard) {
  final raw = heard.trim().replaceFirst(RegExp(r'^[¿¡\s]+'), '');
  final text = normalizeSpeech(raw);
  final words = text.split(' ').where((w) => w.isNotEmpty).toList();
  if (words.isEmpty) return VoiceCommand(VoiceIntent.unknown, raw);

  VoiceCommand of(VoiceIntent intent) => VoiceCommand(intent, raw);
  bool has(String pattern) => RegExp(pattern).hasMatch(text);

  // Leer el texto que ve la cámara, antes que todo: «lee el texto otra vez»
  // no es «repetir». Solo al empezar la frase y con el verbo leer seguido de
  // texto/esto/letrero, o «¿qué dice ahí?», para que una conversación no lo
  // active.
  if (_readTextRequest.hasMatch(words.join(' '))) {
    return of(VoiceIntent.readText);
  }

  // La hora y la fecha se dicen con el reloj del teléfono: antes iban a
  // Gemini y tardaban (o sin Internet no se respondían). «¿A qué hora abre…?»
  // no es pedir la hora.
  if (has(
    r'\b(que hora es|que horas son|que hora tienes|dime la hora|'
    r'me dices la hora|sabes la hora|la hora por favor)\b',
  )) {
    return of(VoiceIntent.time);
  }
  if (has(
    r'\b(que dia es hoy|que dia es|que fecha es|a cuanto estamos|'
    r'a que fecha estamos|en que fecha estamos|dime la fecha)\b',
  )) {
    return of(VoiceIntent.date);
  }

  // La linterna, antes de los avisos: «apaga la luz de la cámara» no es
  // silenciar los avisos.
  const torch =
      r'\b(linterna|flash|flas|luz de la camara|luz del celular|'
      r'luz del telefono)\b';
  if (has(
    r'\b(apaga|apagar|apagame|desactiva|desactivar|quita|quitar)\b.*'
    '$torch',
  )) {
    return of(VoiceIntent.torchOff);
  }
  if (has(
    r'\b(enciende|encender|enciendeme|prende|prender|prendeme|activa|'
    r'activar|pon|usa)\b.*'
    '$torch',
  )) {
    return of(VoiceIntent.torchOn);
  }

  // «Activa la ubicación», «enciende el GPS»: antes que «¿dónde estoy?»
  // («mi ubicación»).
  if (has(
    r'\b(activa|activar|activame|enciende|encender|prende|prender|'
    r'habilita|habilitar|pon|conecta)\b.*\b(ubicacion|gps|localizacion)\b',
  )) {
    return of(VoiceIntent.enableLocation);
  }

  // «Repíteme», «repítemela de nuevo», «repita la instrucción», «¿qué me
  // dijiste?», «¿por dónde sigo?».
  if (has(
        r'\b(repit\w*|repet\w*|otra vez|que dijiste|'
        r'que me dijiste|no escuche|no te escuche|no entendi|no te entendi)\b',
      ) ||
      has(r'\b(por donde sigo|que hago ahora|para donde voy|cual era)\b')) {
    return of(VoiceIntent.repeat);
  }
  if (has(
        r'\b(detener|deten|detenga|parar|para|terminar|termina|finalizar|'
        r'finaliza|cancelar|cancela|salir de)\b.*\b(navegacion|ruta|viaje|'
        r'guia|recorrido)\b',
      ) ||
      has(r'\bya llegue\b')) {
    return of(VoiceIntent.stopNavigation);
  }

  // Avisos de obstáculos de la cámara: distintos de las indicaciones de la
  // ruta, porque durante la navegación funcionan a la vez. Antes de «cállate»
  // y de las reglas generales de silenciar/activar, que no los confundan.
  if (has(
    r'\b(apaga|apagar|desactiva|desactivar|quita|quitar|silencia|'
    r'silenciar|calla|callate)\b.*\b(avisos|alertas|obstaculos|camara)\b',
  )) {
    return of(VoiceIntent.muteAlerts);
  }
  if (has(
    r'\b(activa|activar|enciende|encender|prende|prender|vuelve a '
    r'activar)\b.*\b(avisos|alertas|obstaculos)\b',
  )) {
    return of(VoiceIntent.unmuteAlerts);
  }

  // El tema, antes de las respuestas cortas: «claro» solo es «sí»; el tema
  // pide la frase completa («modo claro», «pon el tema oscuro»).
  if (has(
    r'\b(modo|tema|pantalla|fondo|colores?|vista) (oscur[oa]s?|negr[oa]s?|'
    r'nocturn[oa]|de noche)\b',
  )) {
    return of(VoiceIntent.darkTheme);
  }
  if (has(
    r'\b(modo|tema|pantalla|fondo|colores?|vista) (clar[oa]s?|blanc[oa]s?|'
    r'diurn[oa]|de dia)\b',
  )) {
    return of(VoiceIntent.lightTheme);
  }
  if (has(
    r'\b(cambia|cambiar|cambiame|alterna|alternar|invierte|invertir)\b.*'
    r'\b(tema|colores|modo de color|modo oscuro|modo claro)\b',
  )) {
    return of(VoiceIntent.toggleTheme);
  }

  // El semáforo, antes de «ya» (callarse) y de «qué hay frente a mí»:
  // «¿ya puedo cruzar?», «¿qué color tiene el semáforo de enfrente?».
  if (has(r'\bsemaforos?\b') ||
      has(r'\b(puedo|podemos|se puede) (cruzar|pasar)\b')) {
    return of(VoiceIntent.trafficLight);
  }

  // «Ethan, para»: que se calle (sobre todo para interrumpirlo).
  if (words.length <= 3 &&
      has(
        r'^(para|pare|parale|detente|espera|esperate|basta|ya|calla|callate|'
        r'silencio|stop|alto|chito|shh)\b',
      )) {
    return of(VoiceIntent.hush);
  }

  // Respuestas cortas a una pregunta («sí», «no, gracias», «la segunda»).
  if (words.length <= 4) {
    final index = _optionIndex(text);
    if (index != null) {
      return VoiceCommand(VoiceIntent.choose, raw, index: index);
    }
    if (has(
      r'^(si|claro|dale|correcto|de acuerdo|ok|okay|okey|exacto|eso|'
      r'confirmo|afirmativo|perfecto|listo|vale|bueno|vamos)\b',
    )) {
      return of(VoiceIntent.yes);
    }
    if (has(
      r'^(siguiente|otro|otra|el siguiente|la siguiente|otra opcion|'
      r'mas opciones|la otra|el otro)\b',
    )) {
      return of(VoiceIntent.next);
    }
    if (has(r'^(no|nop|negativo|ninguno|ninguna|incorrecto)\b')) {
      return of(VoiceIntent.no);
    }
    if (has(r'^(cancela|cancelar|cancelalo|olvidalo|olvida|nada|dejalo)\b')) {
      return of(VoiceIntent.cancel);
    }
  }

  if (has(
    r'\b(iniciar|inicia|empezar|empieza|comenzar|comienza|arrancar|'
    r'arranca)\b.*\b(navegacion|ruta|viaje|recorrido)\b',
  )) {
    return of(VoiceIntent.startNavigation);
  }
  if (has(
        r'\b(cuanto|cuanta|que tan)\b.*\b(falta|faltan|lejos|distancia|'
        r'tiempo|demoro|tardo)\b',
      ) ||
      has(r'\bdistancia restante\b')) {
    return of(VoiceIntent.remaining);
  }
  if (has(
        r'\b(deja de escuchar|deja de escucharme|no me escuches|'
        r'no escuches|para de escuchar)\b',
      ) ||
      has(
        r'\b(apaga|apagar|desactiva|desactivar|silencia|pausa|pausar)\b.*'
        r'\bmicrofono\b',
      )) {
    return of(VoiceIntent.stopHandsFree);
  }
  if (has(
        r'\b(escucha siempre|escuchame siempre|vuelve a escuchar|'
        r'sigue escuchando)\b',
      ) ||
      has(
        r'\b(activa|activar|enciende|encender|prende|prender)\b.*'
        r'\bmicrofono\b',
      )) {
    return of(VoiceIntent.startHandsFree);
  }
  if (has(
    r'\b(activa|activar|enciende|encender|prende|prender|vuelve a '
    r'hablar|habla de nuevo)\b.*\b(voz|indicaciones|sonido|audio)\b',
  )) {
    return of(VoiceIntent.unmuteGuidance);
  }
  if (has(
    r'\b(silencio|silencia|silenciar|callate|calla|mute|apaga la voz|'
    r'apagar la voz|desactiva la voz|desactivar la voz|sin voz)\b',
  )) {
    return of(VoiceIntent.muteGuidance);
  }
  if (has(r'\b(que|cual|en que) (pantalla|parte|seccion)\b') ||
      has(r'\bque hay en (la )?pantalla\b') ||
      has(r'\bdonde estoy en la (app|aplicacion)\b')) {
    return of(VoiceIntent.whichScreen);
  }
  if (has(
        r'\b(clima|lloviendo|llover|lluvia|llueve|llovera|lloviznando|'
        r'temperatura|pronostico|sombrilla|paraguas|aguacero)\b',
      ) ||
      has(r'\b(que tiempo hace|como esta el tiempo|hace (frio|calor))\b')) {
    return of(VoiceIntent.weather);
  }
  if (has(
    r'\b(donde estoy|en donde estoy|mi ubicacion|en que calle|'
    r'en que lugar|ubicame|donde me encuentro|donde ando)\b',
  )) {
    return of(VoiceIntent.whereAmI);
  }
  // «¿Hay una persona en frente?», «¿ves alguna silla?», «¿hay alguien?»:
  // antes que «describe», solo si lo que sigue es algo que la cámara
  // reconoce («¿qué hay en frente?» sigue siendo describir).
  for (final match in _objectQuestion.allMatches(text)) {
    final word = match.group(1)!;
    if (objectLabelFor(word) != null) {
      return VoiceCommand(VoiceIntent.findObject, raw, object: word);
    }
  }
  if (has(
        r'\b(que hay|que tengo|que esta)\b.*\b(frente|delante|enfrente|'
        r'adelante|alrededor|cerca)\b',
      ) ||
      has(
        r'\b(que ves|que detectas|describe|describeme|describir|'
        r'obstaculos)\b',
      )) {
    return of(VoiceIntent.describe);
  }
  if (has(r'\b(camara|explorar|entorno)\b')) return of(VoiceIntent.openCamera);
  if (has(
    r'\b(ayuda|ayudame|que puedo decir|que puedo hacer|que puedo pedir|'
    r'comandos|opciones|instrucciones|como funciona|como te uso)\b',
  )) {
    return of(VoiceIntent.help);
  }
  if (has(r'\b(inicio|menu principal|pantalla principal|menu)\b')) {
    return of(VoiceIntent.home);
  }
  if (has(
    r'^(volver|vuelve|vuelvo|atras|regresar|regresa|regresame|salir|'
    r'sal)\b',
  )) {
    return of(VoiceIntent.back);
  }

  final place = _destination(raw, text);
  if (place != null) {
    return VoiceCommand(VoiceIntent.navigateTo, raw, place: place);
  }
  if (has(r'\b(navegacion|navegar|navega|ruta|destino)\b')) {
    return of(VoiceIntent.openNavigation);
  }
  return of(VoiceIntent.unknown);
}

/// El nombre del asistente como lo deja el reconocedor (sin tildes), para
/// aceptarlo delante de una orden («Ethan, lee el texto»).
final _wakeNames = wakeTokens.join('|');

/// «Lee el texto», «léeme el texto», «lee esto», «¿qué dice ahí?» y variantes
/// obvias («¿me puedes leer el letrero?», «¿qué dice ese cartel?»), sobre el
/// texto ya normalizado (sin tildes, signos ni espacios repetidos).
final _readTextRequest = RegExp(
  '^(?:(?:$_wakeNames|por favor|oye|hey|ey)\\s+)*'
  r'(?:(?:me\s+)?(?:puedes|podrias|quieres)\s+)?'
  r'(?:'
  r'(?:lee|leeme|lea|leame|leer|leerme|leelo|me lees|lees)\s+'
  r'(?:(?:que dice|lo que dice|lo que pone)\s+)?'
  r'(?:(?:el|la|este|esta|ese|esa|lo)\s+)?'
  r'(?:texto|letrero|cartel|aviso|rotulo|anuncio|esto|eso|aqui|ahi)'
  r'|'
  r'(?:y\s+)?que (?:dice|pone)\s+(?:ahi|aqui|alli|alla|eso|esto|'
  r'(?:el|la|ese|esa|este|esta)\s+(?:texto|letrero|cartel|aviso|rotulo|'
  r'anuncio|hoja|papel|placa|puerta))'
  r')\b',
);

/// Verbos con los que se pide un destino, seguidos de la preposición.
final _destinationPrefix = RegExp(
  '^(?:(?:por favor|oye|hey|ok|$_wakeNames)\\s+)*'
  r'(?:(?:quiero|quisiera|necesito|me gustaria|puedes|podrias)\s+)?'
  r'(?:llevame|lleveme|llevarme|guiame|guiarme|dirigeme|ir|irme|vamos|voy|'
  r'navegar|navega|navegame|como llego|como llegar|como voy|como ir|'
  r'busca|buscar|buscame|encuentra|ruta|una ruta|la ruta|camino)'
  r'(?:\s+(?:a|al|hasta|hacia|para|por))?\s+',
);

String? _destination(String raw, String text) {
  final match = _destinationPrefix.firstMatch(text);
  if (match == null) return null;
  // [normalizeSpeech] conserva la longitud, así que el índice vale para el
  // texto original y se mantienen tildes y mayúsculas para la búsqueda.
  var place = raw.substring(match.end).trim();
  place = place
      .replaceFirst(
        RegExp(r'[,.\s]*(por favor|gracias)[.!?\s]*$', caseSensitive: false),
        '',
      )
      .replaceAll(RegExp(r'[¿?¡!.]+$'), '')
      .trim();
  return place.length >= 3 ? place : null;
}

const _ordinals = {
  'primera': 1,
  'primero': 1,
  'uno': 1,
  '1': 1,
  'segunda': 2,
  'segundo': 2,
  'dos': 2,
  '2': 2,
  'tercera': 3,
  'tercero': 3,
  'tres': 3,
  '3': 3,
  'cuarta': 4,
  'cuarto': 4,
  'cuatro': 4,
  '4': 4,
  'quinta': 5,
  'quinto': 5,
  'cinco': 5,
  '5': 5,
};

int? _optionIndex(String text) {
  final match = RegExp(
    r'^(?:la |el )?(?:opcion |numero |resultado )?(?:la |el )?'
    r'(primera|primero|segunda|segundo|tercera|tercero|cuarta|cuarto|quinta|'
    r'quinto|uno|dos|tres|cuatro|cinco|[1-5])(?: opcion)?$',
  ).firstMatch(text);
  if (match == null) return null;
  return _ordinals[match[1]];
}

/// Minúsculas, sin tildes y sin signos. Conserva la longitud del texto
/// (cada carácter se reemplaza por uno), para poder recortar el original.
String normalizeSpeech(String text) {
  const from = 'áéíóúüñàèìòùÁÉÍÓÚÜÑ';
  const to = 'aeiouunaeiouaeiouun';
  final buffer = StringBuffer();
  for (final rune in text.toLowerCase().split('')) {
    final i = from.indexOf(rune);
    if (i >= 0) {
      buffer.write(to[i]);
    } else if (RegExp(r'[a-z0-9 ]').hasMatch(rune)) {
      buffer.write(rune);
    } else {
      buffer.write(' ');
    }
  }
  return buffer.toString();
}

/// «hay / ves / detectas / está» y, tras un artículo opcional, la cosa.
final _objectQuestion = RegExp(
  r'\b(?:hay|ves|detectas|esta|estan)\s+'
  r'(?:(?:un|una|unos|unas|algun|alguna|algunos|algunas|el|la|los|las)\s+)?'
  r'(\w+)',
);
