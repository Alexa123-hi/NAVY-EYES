import 'research_annotation.dart' show validateResearchId;

/// Nota breve de un observador con su instante en el reloj de la sesión
/// («Persona aparece al frente y se aproxima.»). Es evidencia de apoyo para
/// el anotador: nunca es un target, no entra en las 308 entradas ni en el
/// modelo, y vive en su propio archivo (`notes/<note_id>.json`).
///
/// Solo la escribe una persona. La app no la rellena con nada automático.
const researchNoteProtocolVersion = 'navi_research_note_v1';

/// Largo máximo: una frase corta, no un relato.
const researchNoteMaxLength = 160;

enum ResearchNoteOrigin {
  /// Marcada durante la captura (el instante es el del toque).
  live,

  /// Añadida al revisar, con un tiempo relativo escrito por la persona.
  review,
}

/// Motivo por el que un texto no se acepta como nota (o null si vale). Las
/// reglas evitan que una nota cargue datos que identifiquen lugares o
/// personas: coordenadas, direcciones, teléfonos, correos o enlaces.
String? noteTextProblem(String text) {
  final t = text.trim();
  if (t.isEmpty) return 'La nota está vacía.';
  if (t.length > researchNoteMaxLength) {
    return 'Máximo $researchNoteMaxLength caracteres.';
  }
  if (RegExp(r'[\u0000-\u001f\u007f]').hasMatch(t)) {
    return 'Una sola línea, sin caracteres de control.';
  }
  if (RegExp(r'-?\d{1,3}[.,]\d{3,}').hasMatch(t)) {
    return 'Parece una coordenada: no escribas ubicaciones.';
  }
  if (RegExp(r'\d{5,}').hasMatch(t)) {
    return 'Números largos (teléfonos, documentos) no se permiten.';
  }
  if (t.contains('#') ||
      RegExp(r'\b(n[°º]|no\.)\s*\d', caseSensitive: false).hasMatch(t)) {
    return 'Parece una dirección: no escribas direcciones.';
  }
  if (t.contains('@') ||
      RegExp(r'https?:|www\.', caseSensitive: false).hasMatch(t)) {
    return 'Sin correos ni enlaces.';
  }
  return null;
}

class ResearchNote {
  ResearchNote({
    required this.noteId,
    required this.sessionId,
    required this.authorId,
    required this.atUs,
    required this.origin,
    required String text,
    required this.createdUtc,
    this.retracted = false,
    this.supersedesId,
    this.protocolVersion = researchNoteProtocolVersion,
  }) : text = text.trim() {
    for (final id in [noteId, sessionId, authorId]) {
      validateResearchId(id);
    }
    if (supersedesId != null) validateResearchId(supersedesId!);
    if (protocolVersion != researchNoteProtocolVersion ||
        atUs < 0 ||
        !createdUtc.isUtc) {
      throw ArgumentError('Nota inválida: protocolo, instante o UTC.');
    }
    if (retracted) {
      // Retirar una nota es otra revisión, sin texto, que la reemplaza.
      if (this.text.isNotEmpty || supersedesId == null) {
        throw ArgumentError('Retirar una nota exige revisión sin texto.');
      }
    } else if (noteTextProblem(this.text) case final problem?) {
      throw ArgumentError(problem);
    }
  }

  final String noteId, sessionId, authorId, text, protocolVersion;

  /// Instante en el reloj monotónico de la sesión (µs).
  final int atUs;
  final ResearchNoteOrigin origin;
  final DateTime createdUtc;
  final bool retracted;
  final String? supersedesId;

  Map<String, Object?> toJson() => {
    'note_id': noteId,
    'session_id': sessionId,
    'author_id': authorId,
    'at_monotonic_us': atUs,
    'origin': origin.name,
    'text': text,
    'retracted': retracted,
    'created_utc': createdUtc.toIso8601String(),
    'supersedes_note_id': supersedesId,
    'protocol_version': protocolVersion,
  };

  factory ResearchNote.fromJson(Map<String, dynamic> j) {
    final origin = ResearchNoteOrigin.values
        .where((o) => o.name == j['origin'])
        .firstOrNull;
    if (origin == null) throw const FormatException('Origen desconocido.');
    final note = ResearchNote(
      noteId: j['note_id'] as String,
      sessionId: j['session_id'] as String,
      authorId: j['author_id'] as String,
      atUs: j['at_monotonic_us'] as int,
      origin: origin,
      text: j['text'] as String,
      retracted: j['retracted'] as bool,
      createdUtc: DateTime.parse(j['created_utc'] as String),
      supersedesId: j['supersedes_note_id'] as String?,
      protocolVersion: j['protocol_version'] as String,
    );
    final keys = note.toJson().keys.toSet();
    if (j.keys.toSet().difference(keys).isNotEmpty ||
        keys.difference(j.keys.toSet()).isNotEmpty) {
      throw const FormatException('Campos desconocidos/faltantes de nota.');
    }
    return note;
  }
}

/// Las notas vigentes: la última revisión de cada cadena, sin las retiradas.
/// Una revisión debe apuntar a la última de su cadena (lo valida el almacén).
List<ResearchNote> currentNotes(List<ResearchNote> all) {
  final superseded = {
    for (final n in all)
      if (n.supersedesId != null) n.supersedesId!,
  };
  return List.unmodifiable(
    all.where((n) => !superseded.contains(n.noteId) && !n.retracted).toList()
      ..sort((a, b) => a.atUs.compareTo(b.atUs)),
  );
}
