import 'package:flutter/material.dart';
import '../services/fusion/fusion_timeline.dart';
import '../services/research/research_annotation.dart';
import '../services/research/research_store.dart';

import '../widgets/voice_screen.dart';

class ResearchAnnotationScreen extends StatefulWidget {
  const ResearchAnnotationScreen({
    super.key,
    required this.store,
    required this.sessionId,
  });
  final ResearchStore store;
  final String sessionId;
  @override
  State<ResearchAnnotationScreen> createState() =>
      _ResearchAnnotationScreenState();
}

class _ResearchAnnotationScreenState extends State<ResearchAnnotationScreen> {
  ResearchCaptureIndex? _capture;
  List<ResearchSegment> _segments = [];
  List<ResearchAnnotation> _annotations = [];
  ResearchSegment? _selected;
  final _segment = TextEditingController(),
      _start = TextEditingController(),
      _end = TextEditingController();
  final _annotator = TextEditingController();
  final Map<String, double?> _targets = {
    for (final k in researchTargetNames) k: null,
  };
  AnnotationStatus _status = AnnotationStatus.pending;
  String? _reason;
  bool _busy = true, _confirmed = false;
  int _editEpoch = 0;
  String? _message;
  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final c = await widget.store.index(widget.sessionId);
      final segments = await widget.store.segments(widget.sessionId);
      final annotations = await widget.store.annotations(widget.sessionId);
      if (!mounted) return;
      setState(() {
        _capture = c;
        _segments = segments;
        _annotations = annotations;
        if (c.records.isNotEmpty && _start.text.isEmpty) {
          _start.text = '${c.records.first.us}';
          _end.text = '${c.records.last.us + 1}';
        }
      });
    } catch (_) {
      if (mounted) {
        setState(
          () => _message =
              'No se puede anotar: sesión incompleta, dañada o no cerrada.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _select(ResearchSegment? s) {
    setState(() {
      _selected = s;
      _targets.updateAll((_, _) => null);
      _editEpoch++;
      _status = AnnotationStatus.pending;
      _reason = null;
      _message = null;
    });
  }

  Future<void> _createSegment() async {
    if (_capture == null) return;
    setState(() => _busy = true);
    try {
      final s = await widget.store.createSegment(
        sessionId: widget.sessionId,
        segmentId: _segment.text.trim(),
        startUs: int.parse(_start.text),
        endUs: int.parse(_end.text),
      );
      await _load();
      if (mounted) _select(s);
    } catch (_) {
      if (mounted) {
        setState(
          () => _message = 'Segmento inválido, vacío, duplicado o solapado.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    if (_selected == null || !_confirmed) return;
    setState(() => _busy = true);
    try {
      final previous = _annotations
          .where(
            (a) =>
                a.segment.segmentId == _selected!.segmentId &&
                a.annotatorId == _annotator.text.trim(),
          )
          .toList();
      final a = ResearchAnnotation(
        annotationId: FusionClock.newSessionId(),
        segment: _selected!,
        annotatorId: _annotator.text.trim(),
        status: _status,
        targets: _targets,
        createdUtc: DateTime.now().toUtc(),
        reasonCode: _status == AnnotationStatus.finalised ? null : _reason,
        supersedesId: previous.isEmpty ? null : previous.last.annotationId,
      );
      await widget.store.saveAnnotation(a);
      await _load();
      if (mounted) {
        setState(
          () => _message =
              'Anotación guardada en archivo separado. Captura original intacta.',
        );
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _message =
              'No se guardó: revisa anotador, seis valores para FINAL o motivo para PENDING/EXCLUDED.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    for (final c in [_segment, _start, _end, _annotator]) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => VoiceScreenArea(
    name: 'Anotación de investigación',
    help:
        'Es una herramienta de investigación. Para salir, usa el botón atrás.',
    child: _content(context),
  );

  Widget _content(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Anotación posterior')),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text(
          'Investigación: completar únicamente después del recorrido, en reposo. '
          'No inferir etiquetas a partir de scores de los modelos. Si no recuerdas o no dispones '
          'de evidencia suficiente, marca PENDING o EXCLUDED.',
        ),
        CheckboxListTile(
          value: _confirmed,
          onChanged: _busy
              ? null
              : (v) => setState(() => _confirmed = v ?? false),
          title: const Text(
            'Confirmo que la captura terminó y estoy en reposo',
          ),
        ),
        if (_busy) const LinearProgressIndicator(),
        if (_message != null)
          Semantics(liveRegion: true, child: Text(_message!)),
        if (_capture case final c?) ...[
          Text(
            'Sesión: ${c.session.sessionId}\nEscenario: ${c.session.scenarioId}\n'
            'Registros: ${c.records.length}. Ventana: [${c.startedUs}, ${c.stoppedUs + 1}) µs.',
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _segment,
            enabled: !_busy && _confirmed,
            decoration: const InputDecoration(labelText: 'segment_id anónimo'),
          ),
          TextField(
            controller: _start,
            enabled: !_busy && _confirmed,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              labelText: 'Inicio monotónico inclusivo (µs)',
            ),
          ),
          TextField(
            controller: _end,
            enabled: !_busy && _confirmed,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              labelText: 'Fin monotónico exclusivo (µs)',
            ),
          ),
          FilledButton(
            onPressed: _busy || !_confirmed ? null : _createSegment,
            child: const Text('Crear segmento'),
          ),
          DropdownButtonFormField<String>(
            initialValue: _selected?.segmentId,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Segmento a anotar'),
            items: [
              for (final s in _segments)
                DropdownMenuItem(
                  value: s.segmentId,
                  child: Text('${s.segmentId}: ${s.recordCount} registros'),
                ),
            ],
            onChanged: _busy || !_confirmed
                ? null
                : (id) =>
                      _select(_segments.firstWhere((s) => s.segmentId == id)),
          ),
          if (_selected != null) ...[
            TextField(
              controller: _annotator,
              enabled: !_busy && _confirmed,
              decoration: const InputDecoration(
                labelText: 'Identificador anónimo del anotador',
              ),
            ),
            const Text(
              '0.00 ninguna · 0.25 baja · 0.50 media · 0.75 alta · 1.00 crítica. '
              'Relevancia = utilidad; urgencia = prioridad temporal de comunicación. Son independientes.',
            ),
            for (final name in researchTargetNames)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: DropdownButtonFormField<double>(
                  key: ValueKey('$_editEpoch:$name'),
                  initialValue: _targets[name],
                  isExpanded: true,
                  decoration: InputDecoration(labelText: name),
                  hint: const Text('Sin evaluar'),
                  items: [
                    for (var i = 0; i < 5; i++)
                      DropdownMenuItem(
                        value: researchTargetValues[i],
                        child: Text(
                          '${researchTargetValues[i].toStringAsFixed(2)} — ${researchTargetLabels[i]}',
                        ),
                      ),
                  ],
                  onChanged: _busy || !_confirmed
                      ? null
                      : (v) => setState(() => _targets[name] = v),
                ),
              ),
            DropdownButtonFormField<AnnotationStatus>(
              key: ValueKey('$_editEpoch:status'),
              initialValue: _status,
              decoration: const InputDecoration(
                labelText: 'Estado de anotación',
              ),
              items: [
                for (final s in AnnotationStatus.values)
                  DropdownMenuItem(
                    value: s,
                    child: Text(annotationStatusNames[s.index]),
                  ),
              ],
              onChanged: _busy || !_confirmed
                  ? null
                  : (v) => setState(() => _status = v!),
            ),
            if (_status != AnnotationStatus.finalised)
              DropdownButtonFormField<String>(
                key: ValueKey('$_editEpoch:reason'),
                initialValue: _reason,
                decoration: const InputDecoration(
                  labelText: 'Motivo obligatorio',
                ),
                items: [
                  for (final r in [
                    'insufficient_evidence',
                    'uncertain_recall',
                    'needs_review',
                    'perception_gap',
                    'protocol_violation',
                  ])
                    DropdownMenuItem(value: r, child: Text(r)),
                ],
                onChanged: _busy || !_confirmed
                    ? null
                    : (v) => setState(() => _reason = v),
              ),
            FilledButton(
              onPressed: _busy || !_confirmed ? null : _save,
              child: const Text('Guardar anotación humana'),
            ),
          ],
          const SizedBox(height: 16),
          for (final a in _annotations)
            Text(
              '${a.segment.segmentId} · ${a.annotatorId} · '
              '${annotationStatusNames[a.status.index]} · revisión ${a.annotationId}',
            ),
        ],
      ],
    ),
  );
}
