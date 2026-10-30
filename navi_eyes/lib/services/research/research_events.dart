import 'dart:convert';
import 'dart:io';

/// Marcadores de eventos de una captura: la persona que graba toca un botón
/// (o baja el volumen) cuando pasa algo. Van a `events.jsonl`, solo con el
/// tiempo relativo y la etiqueta: sin audio, imagen ni coordenadas. Son
/// metadata: no entran en las 308 entradas ni en los 6 targets.
const researchEventsProtocolVersion = 'navi_research_events_v1';

enum ResearchEventLabel {
  door('puerta', 'Puerta'),
  stairs('escalera', 'Escalera'),
  obstacle('obstaculo', 'Obstáculo'),
  vehicle('vehiculo', 'Vehículo'),
  person('persona', 'Persona'),
  turn('giro', 'Giro'),
  curb('borde_anden', 'Borde de andén'),
  generic('marca', 'Marca');

  const ResearchEventLabel(this.wire, this.display);

  /// Nombre en `events.jsonl`.
  final String wire;
  final String display;
}

enum ResearchEventSource {
  button('button'),
  volumeKey('volume_key');

  const ResearchEventSource(this.wire);
  final String wire;
}

class ResearchEvent {
  ResearchEvent({
    required this.atRelativeUs,
    required this.label,
    required this.source,
  }) {
    if (atRelativeUs < 0) throw ArgumentError('Tiempo relativo negativo.');
  }

  /// Microsegundos desde el inicio de la captura.
  final int atRelativeUs;
  final ResearchEventLabel label;
  final ResearchEventSource source;

  Map<String, Object?> toJson() => {
    'at_relative_us': atRelativeUs,
    'label': label.wire,
    'protocol_version': researchEventsProtocolVersion,
    'source': source.wire,
  };

  factory ResearchEvent.fromJson(Map<String, dynamic> j) {
    if (j['protocol_version'] != researchEventsProtocolVersion) {
      throw const FormatException('Protocolo de eventos desconocido.');
    }
    ResearchEventLabel? label;
    for (final l in ResearchEventLabel.values) {
      if (l.wire == j['label']) label = l;
    }
    ResearchEventSource? source;
    for (final s in ResearchEventSource.values) {
      if (s.wire == j['source']) source = s;
    }
    if (label == null || source == null || j.length != 4) {
      throw const FormatException('Evento inválido.');
    }
    return ResearchEvent(
      atRelativeUs: j['at_relative_us'] as int,
      label: label,
      source: source,
    );
  }
}

/// Escribe los eventos en orden sin hacer esperar a quien los marca: [add]
/// solo encola; la escritura va aparte, así un marcador nunca retrasa el
/// muestreo de 1 Hz. Un fallo de escritura se cuenta y no detiene la captura.
class ResearchEventLog {
  ResearchEventLog(this.path);
  final String path;
  final List<String> _queue = [];
  Future<void>? _writing;
  int failed = 0;

  void add(ResearchEvent event) {
    _queue.add(jsonEncode(event.toJson()));
    _writing ??= _drain();
  }

  Future<void> _drain() async {
    while (_queue.isNotEmpty) {
      final batch = _queue.join('\n');
      final count = _queue.length;
      _queue.clear();
      try {
        await File(
          path,
        ).writeAsString('$batch\n', mode: FileMode.append, flush: true);
      } catch (_) {
        failed += count;
      }
    }
    _writing = null;
  }

  /// Espera a que todo lo encolado esté en disco.
  Future<void> close() async {
    while (_writing != null) {
      await _writing;
    }
  }
}
