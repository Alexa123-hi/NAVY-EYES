import 'voice_commands.dart';

/// Cómo escribe el reconocedor en español el nombre «Ethan» (se pronuncia
/// «Itan»), sin tildes. Sirven para aceptarlo delante de una orden en las
/// reglas de [parseVoiceCommand]; el llamado usa [isWakeToken], que acepta
/// además otras grafías con el mismo sonido.
const wakeTokens = {
  'ethan',
  'etan',
  'eitan',
  'eithan',
  'itan',
  'ithan',
  'hitan',
  'ytan',
};

/// Muletillas o ruido corto que el reconocedor pone antes del nombre («a
/// Ethan…», «eh, Ethan…», «bueno, Ethan…»). Solo palabras cortas de relleno:
/// una frase cualquiera antes del nombre («le dije a Ethan que…») no cuenta.
const _fillers = {
  'oye', 'hola', 'ok', 'okey', 'hey', 'ey', 'eh', 'ah', 'ay', 'a', 'e', //
  'y', 'o', 'este', 'bueno', 'pues', 'ya', 'mira',
};

/// El sonido «itan» escrito de cualquier forma: «Ethan», «Eitan», «Hitan»,
/// «Ytan», «Idán»… quedan todos en «itan».
String _sound(String token) {
  var t = token.replaceAll('th', 't');
  if (t.startsWith('h')) t = t.substring(1);
  if (t.startsWith('ei')) {
    t = 'i${t.substring(2)}';
  } else if (t.startsWith('e') || t.startsWith('y')) {
    t = 'i${t.substring(1)}';
  }
  return t.replaceAll('d', 't');
}

const _wakeSounds = {'itan', 'itam', 'iten'};

/// Palabra que es el nombre (ya normalizada, sin tildes ni signos).
bool isWakeToken(String token) =>
    token.length >= 4 && _wakeSounds.contains(_sound(token));

/// Lo que el reconocedor a veces escribe en vez del nombre pero también es
/// otra cosa («y tan», «Iván», «ítem»): solo cuenta como llamado si después
/// viene una orden o una pregunta, o si se dice solo.
const _weakWords = {'ivan', 'item'};
const _weakPairStart = {'y', 'i', 'e', 'hi', 'ey'};
const _weakPairEnd = {'tan', 'tam', 'than'};

/// Primeras palabras de una pregunta o petición tras un llamado dudoso.
const _requestStarts = {
  'que', 'cual', 'cuales', 'como', 'cuando', 'donde', 'cuanto', 'cuanta', //
  'cuantos', 'quien', 'por', 'dime', 'cuentame', 'me', 'puedes', 'podrias',
  'hay', 'hola', 'ayudame', 'quiero', 'necesito',
};

/// Una orden de verdad (no una respuesta corta ni «ya»/«para»).
bool _isRequest(String rest) {
  final words = _normalizedWords(rest);
  if (words.isEmpty) return true;
  if (_requestStarts.contains(words.first)) return true;
  final intent = parseVoiceCommand(rest).intent;
  return !{
    VoiceIntent.unknown,
    VoiceIntent.hush,
    VoiceIntent.yes,
    VoiceIntent.no,
    VoiceIntent.next,
    VoiceIntent.choose,
    VoiceIntent.cancel,
  }.contains(intent);
}

List<String> _normalizedWords(String text) =>
    normalizeSpeech(text).split(' ').where((w) => w.isNotEmpty).toList();

/// Cada palabra de la frase tal cual y normalizada (alineadas).
List<(String, String)> _words(String text) => [
  for (final word in text.trim().split(RegExp(r'\s+')))
    if (word.isNotEmpty) (word, normalizeSpeech(word).trim()),
];

final _leading = RegExp(r'^[\s,.:;!¡¿?]+');
final _trailing = RegExp(r'[\s,]+$');

String _join(Iterable<(String, String)> words) =>
    words.map((w) => w.$1).join(' ');

/// Quita el nombre de la frase («Ethan, ¿qué hora es?» → «qué hora es?»);
/// `null` si no lo llamaron.
String? stripWakeWord(String words) {
  final all = _words(words);
  var i = 0;
  var fillers = 0;
  while (i < all.length) {
    final token = all[i].$2;
    if (isWakeToken(token)) {
      return _join(all.skip(i + 1)).replaceFirst(_leading, '');
    }
    if (i + 1 < all.length &&
        _weakPairStart.contains(token) &&
        _weakPairEnd.contains(all[i + 1].$2)) {
      final rest = _join(all.skip(i + 2)).replaceFirst(_leading, '');
      if (_isRequest(rest)) return rest;
    }
    if (_weakWords.contains(token)) {
      final rest = _join(all.skip(i + 1)).replaceFirst(_leading, '');
      if (_isRequest(rest)) return rest;
    }
    if (fillers < 2 && _fillers.contains(token)) {
      i++;
      fillers++;
      continue;
    }
    break;
  }
  // «…, Ethan»: al final, solo con el nombre claro.
  if (all.length >= 2 && isWakeToken(all.last.$2)) {
    return _join(all.take(all.length - 1)).replaceFirst(_trailing, '');
  }
  return null;
}

/// Dónde está el nombre en las palabras normalizadas: el índice de su última
/// palabra (en «y tan», la de «tan»). Incluye las formas dudosas: sirve para
/// contar llamados frente al eco de la propia voz de Ethan.
List<int> wakePositions(List<String> tokens) => [
  for (var i = 0; i < tokens.length; i++)
    if (isWakeToken(tokens[i]) ||
        _weakWords.contains(tokens[i]) ||
        (i > 0 &&
            _weakPairEnd.contains(tokens[i]) &&
            _weakPairStart.contains(tokens[i - 1])))
      i,
];

/// Lo que se dijo después del último nombre (lo anterior es el eco).
String textAfterLastWake(String heard) {
  final all = _words(heard);
  final positions = wakePositions([for (final w in all) w.$2]);
  if (positions.isEmpty) return heard;
  return _join(all.skip(positions.last + 1)).replaceFirst(_leading, '');
}

/// De las transcripciones alternativas del reconocedor (la primera es la
/// más probable), la primera que llama a Ethan; `null` si ninguna. Así un
/// «y tal, qué hora es» con «Itan, qué hora es» como segunda opción cuenta.
String? pickWakeTranscript(List<String> alternatives) {
  for (final words in alternatives) {
    if (stripWakeWord(words) != null) return words;
  }
  return null;
}
