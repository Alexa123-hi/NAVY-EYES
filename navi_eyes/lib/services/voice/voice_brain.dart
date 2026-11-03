import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../config/gemini_config.dart';
import '../navigation/routing_service.dart';
import 'voice_commands.dart';

/// Lo que el asistente sabe del momento, para entender la frase.
class VoiceContext {
  const VoiceContext({
    required this.screen,
    required this.screenHelp,
    this.pendingQuestion,
  });

  /// Pantalla abierta («Navegación»).
  final String screen;

  /// Qué se puede hacer en ella (incluye si hay una ruta activa).
  final String screenHelp;

  /// Pregunta que el asistente acaba de hacer y espera respuesta.
  final String? pendingQuestion;
}

/// Entiende una frase libre y la convierte en una orden de la app (o en una
/// respuesta de conversación). `null` = no pudo; se usan las reglas.
abstract interface class VoiceBrain {
  Future<VoiceCommand?> understand(String heard, VoiceContext context);

  /// Lo que dijo el asistente, como contexto para la siguiente frase.
  void rememberSpoken(String text);

  /// Cómo le fue a la última consulta (para el modo técnico).
  String get status;
}

/// Gemini como «cerebro»: solo entiende y redacta. Las acciones (buscar,
/// calcular la ruta, GPS, cámara) las sigue haciendo la app con datos reales,
/// así que no puede inventar calles ni distancias ni decir que es seguro
/// cruzar.
class GeminiBrain implements VoiceBrain {
  GeminiBrain({
    String? apiKey,
    String? model,
    RoutingTransport? transport,
    DateTime Function()? now,
  }) : _apiKey = apiKey ?? GeminiConfig.apiKey,
       _model = model ?? GeminiConfig.model,
       _transport = transport ?? const HttpRoutingTransport(),
       _now = now ?? DateTime.now;

  final String _apiKey;
  final String _model;
  final RoutingTransport _transport;
  final DateTime Function() _now;

  /// Con datos móviles puede tardar varios segundos; mientras, la barra dice
  /// «Un momento…». Si se pasa, se responde con las reglas.
  static const timeout = Duration(seconds: 10);

  /// Solo al agotar la cuota (HTTP 429) se descansa un poco: cualquier otro
  /// fallo (una demora, la red) se reintenta en la siguiente frase.
  static const pauseAfterQuota = Duration(seconds: 20);

  /// Últimos turnos, para entender «sí, esa», «y cuánto falta» o
  /// «explícamelo más fácil». Solo en memoria: nada se guarda en disco.
  static const historyTurns = 6;

  /// Una conversación vieja ya no es contexto: pasado este tiempo sin hablar
  /// se olvida.
  static const historyMaxAge = Duration(minutes: 10);

  /// Cada frase guardada se recorta a este largo, para que el contexto no
  /// crezca sin límite (unos 6 × 2 × 600 caracteres como máximo).
  static const historyEntryMaxChars = 600;

  final _history = <({String role, String text, DateTime at})>[];
  DateTime? _pausedUntil;

  /// Cómo le fue a la última consulta (para el modo técnico).
  @override
  String get status => _status;
  String _status = 'Todavía no se ha usado';

  @override
  void rememberSpoken(String text) => _remember('model', text);

  void _remember(String role, String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    _history.add((
      role: role,
      text: trimmed.length > historyEntryMaxChars
          ? trimmed.substring(0, historyEntryMaxChars)
          : trimmed,
      at: _now(),
    ));
    while (_history.length > historyTurns * 2) {
      _history.removeAt(0);
    }
  }

  /// Lo que se le pasa a Gemini como conversación reciente.
  @visibleForTesting
  List<({String role, String text})> get recentHistory {
    final cutoff = _now().subtract(historyMaxAge);
    _history.removeWhere((turn) => turn.at.isBefore(cutoff));
    return [for (final turn in _history) (role: turn.role, text: turn.text)];
  }

  @override
  Future<VoiceCommand?> understand(String heard, VoiceContext context) async {
    final paused = _pausedUntil;
    if (_apiKey.isEmpty || (paused != null && _now().isBefore(paused))) {
      return null;
    }
    final watch = Stopwatch()..start();
    try {
      final response = await _transport
          .postJson(
            Uri.parse(
              'https://generativelanguage.googleapis.com/v1beta/models/'
              '$_model:generateContent',
            ),
            headers: {
              'X-Goog-Api-Key': _apiKey,
              HttpHeaders.contentTypeHeader: 'application/json',
            },
            body: _request(heard, context),
          )
          .timeout(timeout);
      if (response.statusCode == 429) {
        _pausedUntil = _now().add(pauseAfterQuota);
        throw const HttpException('cuota gratuita agotada por ahora (429)');
      }
      if (response.statusCode != 200) {
        throw HttpException('Gemini respondió ${response.statusCode}');
      }
      final command = parseBrainResponse(heard, response.body);
      _remember('user', heard);
      final seconds = (watch.elapsedMilliseconds / 1000).toStringAsFixed(1);
      _status = command == null
          ? 'Respuesta sin orden válida ($seconds s)'
          : 'Funcionando · $_model · $seconds s';
      return command;
    } on TimeoutException {
      _status = 'Tardó más de ${timeout.inSeconds} s (red lenta)';
      debugPrint('NAVI-EYES.Voice: Gemini: $_status');
      return null;
    } on Object catch (error) {
      _status = 'Error: $error';
      debugPrint('NAVI-EYES.Voice: Gemini no disponible: $error');
      return null;
    }
  }

  Map<String, Object?> _request(String heard, VoiceContext context) => {
    'systemInstruction': {
      'parts': [
        {'text': brainInstructions},
      ],
    },
    'contents': [
      {
        'role': 'user',
        'parts': [
          {'text': _prompt(heard, context)},
        ],
      },
    ],
    'generationConfig': {
      'responseMimeType': 'application/json',
      'responseSchema': _schema,
      'temperature': 0.4,
      'maxOutputTokens': 200,
    },
  };

  /// El historial va como transcripción (los avisos de la ruta hacen que el
  /// asistente hable varias veces seguidas, y Gemini exige turnos alternos).
  String _prompt(String heard, VoiceContext context) {
    final history = recentHistory;
    final lines = [
      if (history.isNotEmpty) ...[
        'Conversación reciente:',
        for (final turn in history)
          '${turn.role == 'user' ? 'Persona' : 'Ethan'}: ${turn.text}',
        '',
      ],
      'Ahora es ${_spokenNow()}.',
      'Pantalla: ${context.screen}. ${context.screenHelp}',
      if (context.pendingQuestion case final question?)
        'Acabas de preguntar: «$question»',
      'La persona dijo: «$heard»',
    ];
    return lines.join('\n');
  }

  String _spokenNow() {
    const days = [
      'lunes',
      'martes',
      'miércoles',
      'jueves',
      'viernes',
      'sábado',
      'domingo',
    ];
    const months = [
      'enero',
      'febrero',
      'marzo',
      'abril',
      'mayo',
      'junio',
      'julio',
      'agosto',
      'septiembre',
      'octubre',
      'noviembre',
      'diciembre',
    ];
    final now = _now();
    final minutes = now.minute.toString().padLeft(2, '0');
    return '${days[now.weekday - 1]} ${now.day} de ${months[now.month - 1]} '
        'de ${now.year}, ${now.hour}:$minutes';
  }

  static final _schema = {
    'type': 'OBJECT',
    'properties': {
      'intent': {
        'type': 'STRING',
        'enum': [for (final intent in VoiceIntent.values) intent.name],
      },
      'place': {'type': 'STRING'},
      'index': {'type': 'INTEGER'},
      'reply': {'type': 'STRING'},
      'object': {'type': 'STRING'},
    },
    'required': ['intent'],
  };
}

/// Instrucciones para Gemini. Lo importante: elegir una acción de la lista y,
/// solo en conversación, responder breve y sin inventar datos del entorno.
const brainInstructions = '''
Eres Ethan, el asistente de voz de NAVI-EYES, una app de movilidad para personas ciegas o con baja visión en Colombia. Todo lo que respondas se lee en voz alta.

Tu trabajo: entender lo que dijo la persona (puede venir con errores del reconocedor de voz) y elegir UNA acción en "intent":
- navigateTo: quiere ir a un lugar. Pon en "place" solo el lugar o la dirección, tal como lo diría un buscador ("biblioteca central", "calle 15 # 24-10", "hospital departamental de Villavicencio").
- whereAmI: quiere saber dónde está o su dirección.
- enableLocation: que actives o enciendas la ubicación o el GPS. La app abre el aviso de Android.
- weather: el clima, si está lloviendo o va a llover, la temperatura, si debe llevar sombrilla. La app consulta el clima real de su ubicación y lo dice; tú no lo respondas.
- remaining: cuánto falta (distancia o tiempo) en la ruta.
- startNavigation, stopNavigation: iniciar o detener la ruta.
- hush: que te calles o dejes de hablar ("para", "espera", "cállate").
- repeat: repetir lo último o la indicación de la ruta ("repíteme la instrucción", "¿qué me dijiste?", "dímelo otra vez", "¿por dónde sigo?", "¿qué hago ahora?"). Durante la navegación la app dice la indicación actual con datos reales. muteGuidance / unmuteGuidance: silenciar o activar las indicaciones de la ruta ("silencia las indicaciones", "activa la voz").
- muteAlerts / unmuteAlerts: silenciar o activar los avisos de obstáculos y la descripción automática de la cámara ("silencia los avisos", "activa los avisos"). Son distintos de las indicaciones de la ruta.
- openCamera: explorar el entorno con la cámara. describe: qué hay frente a ella / qué detecta la cámara.
- findObject: pregunta si la cámara ve algo concreto ("¿hay una persona en frente?", "¿ves alguna silla?", "¿hay alguien?"). Pon en "object" solo esa cosa en singular ("persona", "silla", "carro"). La app lo busca con la cámara; tú no lo respondas.
- trafficLight: de qué color está el semáforo, si puede cruzar o si el semáforo está en rojo o en verde. La app mira el semáforo con la cámara y lo dice; tú no lo respondas.
- readText: leer en voz alta un texto que ve la cámara (un letrero, una hoja, el nombre o número de una puerta). La app lo lee con su OCR en el teléfono; tú no lo respondas ni lo inventes.
- openNavigation: abrir la navegación sin decir a dónde. back: volver. home: ir al inicio.
- darkTheme / lightTheme: poner la app en modo oscuro o en modo claro. toggleTheme: cambiar el tema sin decir cuál.
- whichScreen: en qué pantalla está. help: qué puede pedir.
- stopHandsFree: SOLO si pide explícitamente que dejes de escuchar o apagues el micrófono. Una despedida («gracias», «ya terminé», «eso es todo») es chat. startHandsFree: que vuelvas a escuchar siempre.
- yes, no, next, choose (con "index" desde 1), cancel: respuestas a una pregunta que acabas de hacer.
- torchOn / torchOff: encender o apagar la linterna o el flash de la cámara del celular. La app lo hace; tú no lo respondas.
- time: qué hora es. date: qué día es hoy o la fecha. La app las dice con el reloj del teléfono; tú no las respondas.
- chat: conversación o una pregunta general (saludo, gracias, un chiste, qué eres, una duda de conocimiento general). Pon la respuesta en "reply".
- unknown: no se entiende o no es para ti.

Reglas para "reply" (solo con chat o unknown):
- Español natural, cálido y con algo de humor cuando venga al caso, como hablaría una persona en Colombia. Puedes conversar con libertad: contar un chiste corto, opinar, responder dudas generales. Máximo dos o tres frases cortas. Sin emojis, listas ni markdown, pero con la puntuación normal del español (¿?, ¡!, comas) para que la voz entone bien. Ejemplo: "¿Sabes por qué el libro de matemáticas está triste? ¡Porque tiene muchos problemas!"
- Con la seguridad no se bromea: si preguntan por cruzar, obstáculos o peligros, responde serio y claro.
- NUNCA digas que es seguro cruzar, que no hay obstáculos o que el camino está libre. No inventes lugares, calles, distancias, el clima ni lo que hay alrededor: eso solo lo sabe la app con sus sensores (para el clima usa weather). Si te lo preguntan, ofrece la acción correspondiente (por ejemplo, la cámara o dónde estoy).
- Recuerda que Ethan no reemplaza el bastón blanco ni el perro guía.
- Si es unknown, pide con amabilidad que lo repita o sugiere decir ayuda.
''';

/// Convierte la respuesta JSON de Gemini en una orden. Público para tests.
VoiceCommand? parseBrainResponse(String heard, String body) {
  final root = jsonDecode(body) as Map<String, dynamic>;
  final candidates = root['candidates'] as List<dynamic>?;
  if (candidates == null || candidates.isEmpty) return null;
  final parts =
      ((candidates.first as Map<String, dynamic>)['content']
              as Map<String, dynamic>?)?['parts']
          as List<dynamic>?;
  if (parts == null || parts.isEmpty) return null;
  final text = (parts.first as Map<String, dynamic>)['text'] as String?;
  if (text == null) return null;
  final data = jsonDecode(text) as Map<String, dynamic>;
  final intent = VoiceIntent.values
      .where((i) => i.name == data['intent'])
      .firstOrNull;
  if (intent == null) return null;
  final place = (data['place'] as String?)?.trim();
  final index = (data['index'] as num?)?.toInt();
  final reply = (data['reply'] as String?)?.trim();
  final object = (data['object'] as String?)?.trim();
  // Sin lugar no se puede navegar; sin número no se puede elegir.
  if (intent == VoiceIntent.navigateTo && (place == null || place.length < 2)) {
    return VoiceCommand(VoiceIntent.openNavigation, heard);
  }
  if (intent == VoiceIntent.choose && (index == null || index < 1)) {
    return null;
  }
  // Sin la cosa buscada, se describe lo que ve.
  if (intent == VoiceIntent.findObject && (object == null || object.isEmpty)) {
    return VoiceCommand(VoiceIntent.describe, heard);
  }
  return VoiceCommand(
    intent,
    heard,
    place: place,
    index: index,
    reply: reply == null || reply.isEmpty ? null : reply,
    object: object,
  );
}
