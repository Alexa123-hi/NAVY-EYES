/// Prepara para la voz el texto que reconoció el OCR, sin reescribirlo: no
/// corrige, no resume ni traduce, solo lee lo que se reconoció.
///
/// - Junta los espacios repetidos y quita los de los bordes de cada línea.
/// - Descarta las líneas sin ninguna letra ni número (rayas, puntos sueltos).
/// - Quita una línea o un bloque idéntico al inmediatamente anterior (sin
///   mirar mayúsculas): el motor a veces repite el mismo texto. Una repetición
///   no seguida se conserva, porque puede estar escrita así.
/// - Une las líneas de un bloque con un espacio (un párrafo cortado en
///   renglones se lee seguido) y los bloques con un salto de línea, que la voz
///   convierte en pausa.
///
/// Mantiene el orden del motor. Devuelve '' si no queda nada legible.
String cleanRecognizedText(List<List<String>> blocks) {
  final kept = <String>[];
  String? previousBlock;
  for (final block in blocks) {
    final lines = <String>[];
    String? previousLine;
    for (final line in block) {
      final text = line.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (!_legible.hasMatch(text)) continue;
      final key = text.toLowerCase();
      if (key == previousLine) continue;
      previousLine = key;
      lines.add(text);
    }
    if (lines.isEmpty) continue;
    final joined = lines.join(' ');
    final key = joined.toLowerCase();
    if (key == previousBlock) continue;
    previousBlock = key;
    kept.add(joined);
  }
  return kept.join('\n');
}

final _legible = RegExp(r'[\p{L}\p{N}]', unicode: true);
