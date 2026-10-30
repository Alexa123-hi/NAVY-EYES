import 'package:flutter/material.dart';
import '../services/fusion/fusion_timeline.dart';
import '../services/research/research_adjudication.dart';
import '../services/research/research_annotation.dart';
import '../services/research/research_annotation_guide.dart';
import '../services/research/research_evidence.dart';
import '../services/research/research_note.dart';
import '../services/research/research_store.dart';
import '../services/research/research_time.dart';

import '../widgets/voice_screen.dart';

const _reasonCodes = [
  'insufficient_evidence',
  'uncertain_recall',
  'needs_review',
  'perception_gap',
  'protocol_violation',
];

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
  List<ResearchNote> _notes = [];
  ResearchSegment? _selected;
  SegmentEvidence? _evidence;
  SegmentReview? _review;

  // Intervalo nuevo, en tiempo relativo de la sesión.
  final _segment = TextEditingController(),
      _start = TextEditingController(text: '00:00'),
      _end = TextEditingController(text: sessionEndKeyword);
  SegmentPreview? _preview;
  SegmentEvidence? _previewEvidence;
  String? _previewFor;

  final _annotator = TextEditingController();
  final Map<String, double?> _targets = {
    for (final k in researchTargetNames) k: null,
  };
  AnnotationStatus _status = AnnotationStatus.pending;
  String? _reason;

  /// Solo metadata de auditoría: true si quien anota abrió la evidencia de
  /// este segmento antes de guardar. No cambia ninguna etiqueta.
  bool _evidenceConsulted = false;
  bool _previewEvidenceOpened = false;

  final _adjudicator = TextEditingController();
  final Map<String, double?> _adjudicated = {
    for (final k in researchTargetNames) k: null,
  };
  AdjudicationStatus _adjudicationStatus = AdjudicationStatus.resolved;
  String? _adjudicationReason;
  bool _adjudicatorException = false;

  final _noteTime = TextEditingController(),
      _noteAuthor = TextEditingController(),
      _noteText = TextEditingController();
  ResearchNote? _correcting;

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
      final notes = await widget.store.notes(widget.sessionId);
      if (!mounted) return;
      setState(() {
        _capture = c;
        _segments = segments;
        _annotations = annotations;
        _notes = notes;
      });
      if (_selected case final s?) await _loadSegmentDetails(s);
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

  Future<void> _loadSegmentDetails(ResearchSegment s) async {
    final evidence = await widget.store.evidence(
      widget.sessionId,
      s.startUs,
      s.endUs,
    );
    final review = await widget.store.review(widget.sessionId, s.segmentId);
    if (!mounted || _selected?.segmentId != s.segmentId) return;
    setState(() {
      _evidence = evidence;
      _review = review;
    });
  }

  void _select(ResearchSegment? s) {
    setState(() {
      _selected = s;
      _evidence = null;
      _review = null;
      _targets.updateAll((_, _) => null);
      _adjudicated.updateAll((_, _) => null);
      _editEpoch++;
      _status = AnnotationStatus.pending;
      _reason = null;
      _evidenceConsulted = false;
      _adjudicationStatus = AdjudicationStatus.resolved;
      _adjudicationReason = null;
      _message = null;
    });
    if (s != null) _loadSegmentDetails(s);
  }

  String get _intervalKey => '${_start.text}|${_end.text}';

  /// Revisa el intervalo escrito: qué filas exactas entrarían y su evidencia.
  /// No crea nada.
  Future<void> _reviewInterval() async {
    final c = _capture;
    if (c == null) return;
    setState(() {
      _preview = null;
      _previewEvidence = null;
      _previewFor = null;
      _previewEvidenceOpened = false;
      _message = null;
    });
    try {
      final preview = previewSegment(c, _start.text, _end.text);
      setState(() => _busy = true);
      final evidence = await widget.store.evidence(
        widget.sessionId,
        preview.startUs,
        preview.endUs,
      );
      if (!mounted) return;
      setState(() {
        _preview = preview;
        _previewEvidence = evidence;
        _previewFor = _intervalKey;
      });
    } on FormatException catch (e) {
      setState(() => _message = e.message);
    } on SegmentWindowException catch (e) {
      setState(() => _message = e.message);
    } catch (_) {
      setState(() => _message = 'No se pudo revisar el intervalo.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _createSegment() async {
    final preview = _preview;
    if (preview == null || _previewFor != _intervalKey) return;
    // Quien abrió la evidencia del intervalo al crearlo ya la consultó.
    final consulted = _previewEvidenceOpened;
    setState(() => _busy = true);
    try {
      final s = await widget.store.createSegment(
        sessionId: widget.sessionId,
        segmentId: _segment.text.trim(),
        startUs: preview.startUs,
        endUs: preview.endUs,
      );
      setState(() {
        _preview = null;
        _previewEvidence = null;
        _previewFor = null;
      });
      await _load();
      if (mounted) {
        _select(s);
        if (consulted) setState(() => _evidenceConsulted = true);
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _message =
              'Segmento inválido, duplicado o solapado con otro. '
              'Revisa el segment_id y el intervalo.',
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
        evidenceConsulted: _evidenceConsulted,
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

  Future<void> _saveAdjudication() async {
    final review = _review;
    if (_selected == null || review == null || !_confirmed) return;
    setState(() => _busy = true);
    try {
      await widget.store.saveAdjudication(
        ResearchAdjudication(
          adjudicationId: FusionClock.newSessionId(),
          segment: _selected!,
          adjudicatorId: _adjudicator.text.trim(),
          status: _adjudicationStatus,
          adjudicatorRole: _adjudicatorException
              ? AdjudicatorRole.annotatorException
              : AdjudicatorRole.independent,
          reviewedAnnotationIds: review.agreement.finalIds,
          targets: _adjudicated,
          createdUtc: DateTime.now().toUtc(),
          reasonCode: _adjudicationStatus == AdjudicationStatus.resolved
              ? null
              : _adjudicationReason,
          supersedesId: review.adjudication?.adjudicationId,
        ),
      );
      await _load();
      if (mounted) {
        setState(() => _message = 'Adjudicación guardada en archivo aparte.');
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _message =
              'No se guardó la adjudicación: revisa el adjudicador, seis valores '
              'para RESOLVED o motivo para EXCLUDED.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _saveNote({bool retract = false}) async {
    final c = _capture;
    if (c == null || !_confirmed) return;
    final correcting = _correcting;
    setState(() => _busy = true);
    try {
      final atUs = retract
          ? correcting!.atUs
          : c.window.toMonotonic(parseSessionTime(_noteTime.text));
      if (atUs > c.stoppedUs) {
        throw const SegmentWindowException(SegmentWindowError.outsideSession);
      }
      await widget.store.saveNote(
        ResearchNote(
          noteId: FusionClock.newSessionId(),
          sessionId: widget.sessionId,
          authorId: _noteAuthor.text.trim(),
          atUs: atUs,
          origin: correcting?.origin ?? ResearchNoteOrigin.review,
          text: retract ? '' : _noteText.text,
          retracted: retract,
          createdUtc: DateTime.now().toUtc(),
          supersedesId: correcting?.noteId,
        ),
      );
      _noteText.clear();
      _correcting = null;
      await _load();
      if (mounted) {
        setState(
          () => _message = retract ? 'Nota retirada.' : 'Nota guardada.',
        );
      }
    } on FormatException catch (e) {
      if (mounted) setState(() => _message = e.message);
    } on SegmentWindowException catch (e) {
      if (mounted) setState(() => _message = e.message);
    } on ArgumentError catch (e) {
      if (mounted) setState(() => _message = 'Nota no guardada: ${e.message}');
    } catch (_) {
      if (mounted) setState(() => _message = 'Nota no guardada.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _startCorrection(ResearchNote note) {
    final c = _capture;
    if (c == null) return;
    setState(() {
      _correcting = note;
      _noteTime.text = formatSessionTime(c.window.toRelative(note.atUs));
      _noteAuthor.text = note.authorId;
      _noteText.text = note.text;
    });
  }

  @override
  void dispose() {
    for (final c in [
      _segment,
      _start,
      _end,
      _annotator,
      _adjudicator,
      _noteTime,
      _noteAuthor,
      _noteText,
    ]) {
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

  String _segmentLabel(ResearchSegment s, SessionWindow w) =>
      '${s.segmentId} · ${formatSessionTime(w.toRelative(s.startUs))}–'
      '${formatSessionTime(w.toRelative(s.endUs))} · ${s.recordCount} registros';

  Widget _content(BuildContext context) {
    final editable = !_busy && _confirmed;
    return Scaffold(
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
              'Registros: ${c.records.length}. '
              'Duración: ${formatSessionTime(c.window.durationUs)} '
              '(tiempos relativos al inicio de la captura).',
            ),
            const _TargetGuide(),
            const SizedBox(height: 8),
            Text(
              'Nuevo segmento',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            TextField(
              controller: _segment,
              enabled: editable,
              decoration: const InputDecoration(
                labelText: 'segment_id anónimo',
              ),
            ),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    key: const ValueKey('segment-start'),
                    controller: _start,
                    enabled: editable,
                    onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(
                      labelText: 'Inicio (mm:ss)',
                      helperText: 'Incluido',
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    key: const ValueKey('segment-end'),
                    controller: _end,
                    enabled: editable,
                    onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(
                      labelText: 'Fin (mm:ss o «fin»)',
                      helperText: 'Excluido',
                    ),
                  ),
                ),
              ],
            ),
            OutlinedButton(
              onPressed: editable ? _reviewInterval : null,
              child: const Text('Revisar intervalo'),
            ),
            if (_preview case final p? when _previewFor == _intervalKey) ...[
              Text(
                'Intervalo ${p.startText} – ${p.endText}: ${p.records.length} '
                'registros, del ${p.firstRecordTime} al ${p.lastRecordTime}.',
              ),
              if (_previewEvidence case final e?)
                _EvidencePanel(
                  key: ValueKey('preview-evidence:$_previewFor'),
                  evidence: e,
                  onOpened: () => _previewEvidenceOpened = true,
                ),
            ],
            FilledButton(
              onPressed:
                  editable && _preview != null && _previewFor == _intervalKey
                  ? _createSegment
                  : null,
              child: const Text('Crear segmento'),
            ),
            const Divider(),
            DropdownButtonFormField<String>(
              initialValue: _selected?.segmentId,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Segmento a anotar'),
              items: [
                for (final s in _segments)
                  DropdownMenuItem(
                    value: s.segmentId,
                    child: Text(_segmentLabel(s, c.window)),
                  ),
              ],
              onChanged: editable
                  ? (id) =>
                        _select(_segments.firstWhere((s) => s.segmentId == id))
                  : null,
            ),
            if (_selected != null) ...[
              if (_evidence case final e?)
                _EvidencePanel(
                  key: ValueKey('evidence:$_editEpoch'),
                  evidence: e,
                  onOpened: () {
                    if (!_evidenceConsulted) {
                      setState(() => _evidenceConsulted = true);
                    }
                  },
                ),
              Text(
                _evidenceConsulted
                    ? 'Evidencia consultada: sí. Se registra solo para auditoría.'
                    : 'Evidencia consultada: no. Abrirla es opcional; se '
                          'registra solo para auditoría.',
              ),
              TextField(
                controller: _annotator,
                enabled: editable,
                decoration: const InputDecoration(
                  labelText: 'Identificador anónimo del anotador',
                ),
              ),
              const Text(
                'Cada selector empieza sin evaluar. 0.00 es un juicio real '
                '(ninguna), no «sin dato». Relevancia = utilidad; urgencia = '
                'qué tan pronto. Son independientes.',
              ),
              ..._targetSelectors(_targets, 'annotation', editable),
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
                onChanged: editable
                    ? (v) => setState(() => _status = v!)
                    : null,
              ),
              if (_status != AnnotationStatus.finalised)
                DropdownButtonFormField<String>(
                  key: ValueKey('$_editEpoch:reason'),
                  initialValue: _reason,
                  decoration: const InputDecoration(
                    labelText: 'Motivo obligatorio',
                  ),
                  items: [
                    for (final r in _reasonCodes)
                      DropdownMenuItem(value: r, child: Text(r)),
                  ],
                  onChanged: editable
                      ? (v) => setState(() => _reason = v)
                      : null,
                ),
              FilledButton(
                onPressed: editable ? _save : null,
                child: const Text('Guardar anotación humana'),
              ),
              if (_review case final r?) ..._reviewSection(r, editable),
            ],
            const Divider(),
            ..._notesSection(c, editable),
            const Divider(),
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

  List<Widget> _targetSelectors(
    Map<String, double?> values,
    String scope,
    bool editable,
  ) => [
    for (final name in researchTargetNames)
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: DropdownButtonFormField<double>(
          key: ValueKey('$_editEpoch:$scope:$name'),
          initialValue: values[name],
          isExpanded: true,
          decoration: InputDecoration(labelText: name),
          hint: const Text('Sin evaluar'),
          items: [
            for (var i = 0; i < 5; i++)
              DropdownMenuItem(
                value: researchTargetValues[i],
                child: Text(
                  '${researchTargetValues[i].toStringAsFixed(2)} — ${guideLevels[i].name}',
                ),
              ),
          ],
          onChanged: editable ? (v) => setState(() => values[name] = v) : null,
        ),
      ),
  ];

  List<Widget> _reviewSection(SegmentReview review, bool editable) {
    final agreement = review.agreement;
    final status = review.status;
    return [
      const SizedBox(height: 12),
      Text(
        'Comparación entre anotadores: '
        '${segmentReviewStatusNames[status.index]}',
        style: Theme.of(context).textTheme.titleMedium,
      ),
      Text(
        'FINAL vigentes: ${agreement.finals.length}'
        '${agreement.notFinal.isEmpty ? '' : ' · sin terminar: ${agreement.notFinal.map((a) => a.annotatorId).join(', ')}'}. '
        'Mira esta comparación solo cuando todos hayan terminado.',
      ),
      if (agreement.finals.length >= 2)
        for (final d in agreement.differences)
          Text(
            '${d.target}: ${d.annotatorA} ${d.valueA.toStringAsFixed(2)} · '
            '${d.annotatorB} ${d.valueB.toStringAsFixed(2)}'
            '${d.discrepant ? '  ⚠ diferencia > 0.25' : ''}',
          ),
      if (status == SegmentReviewStatus.adjudicated)
        Text(
          'Adjudicado por ${review.adjudication!.adjudicatorId} '
          '(${adjudicationStatusNames[review.adjudication!.status.index]}).',
        ),
      if (agreement.baseStatus == SegmentReviewStatus.needsAdjudication) ...[
        Text(
          status == SegmentReviewStatus.adjudicated
              ? 'Puedes revisar la adjudicación (queda como nueva revisión).'
              : 'Pendiente de adjudicación humana: no se promedia ni se elige '
                    'un valor automáticamente.',
        ),
        TextField(
          controller: _adjudicator,
          enabled: editable,
          decoration: const InputDecoration(
            labelText: 'Identificador anónimo del adjudicador',
          ),
        ),
        CheckboxListTile(
          value: _adjudicatorException,
          onChanged: editable
              ? (v) => setState(() => _adjudicatorException = v ?? false)
              : null,
          title: const Text(
            'Excepción: quien adjudica también anotó este segmento',
          ),
          subtitle: const Text(
            'Lo normal es una tercera persona. La excepción queda registrada.',
          ),
        ),
        ..._targetSelectors(_adjudicated, 'adjudication', editable),
        DropdownButtonFormField<AdjudicationStatus>(
          key: ValueKey('$_editEpoch:adjudication-status'),
          initialValue: _adjudicationStatus,
          decoration: const InputDecoration(labelText: 'Decisión'),
          items: [
            for (final s in AdjudicationStatus.values)
              DropdownMenuItem(
                value: s,
                child: Text(adjudicationStatusNames[s.index]),
              ),
          ],
          onChanged: editable
              ? (v) => setState(() => _adjudicationStatus = v!)
              : null,
        ),
        if (_adjudicationStatus == AdjudicationStatus.excluded)
          DropdownButtonFormField<String>(
            key: ValueKey('$_editEpoch:adjudication-reason'),
            initialValue: _adjudicationReason,
            decoration: const InputDecoration(labelText: 'Motivo obligatorio'),
            items: [
              for (final r in _reasonCodes)
                DropdownMenuItem(value: r, child: Text(r)),
            ],
            onChanged: editable
                ? (v) => setState(() => _adjudicationReason = v)
                : null,
          ),
        FilledButton(
          onPressed: editable ? _saveAdjudication : null,
          child: const Text('Guardar adjudicación'),
        ),
      ],
    ];
  }

  List<Widget> _notesSection(ResearchCaptureIndex c, bool editable) {
    final current = currentNotes(_notes);
    final problem = _noteText.text.trim().isEmpty
        ? null
        : noteTextProblem(_noteText.text);
    return [
      Text(
        'Notas del observador',
        style: Theme.of(context).textTheme.titleMedium,
      ),
      const Text(
        'Evidencia de apoyo, no target: no entra en las 308 entradas ni en el '
        'modelo. Describe lo que ocurrió («Persona aparece al frente y se '
        'aproxima»). No escribas direcciones, lugares, nombres ni números.',
      ),
      for (final n in current)
        ListTile(
          dense: true,
          title: Text(n.text),
          subtitle: Text(
            '${formatSessionTime(c.window.toRelative(n.atUs))} · ${n.authorId} · '
            '${n.origin == ResearchNoteOrigin.live ? 'marcada en vivo' : 'añadida al revisar'}',
          ),
          trailing: TextButton(
            onPressed: editable ? () => _startCorrection(n) : null,
            child: const Text('Corregir'),
          ),
        ),
      if (_correcting != null)
        Text('Corrigiendo la nota de las ${_noteTime.text}.'),
      TextField(
        controller: _noteTime,
        enabled: editable,
        decoration: const InputDecoration(labelText: 'Momento (mm:ss)'),
      ),
      TextField(
        controller: _noteAuthor,
        enabled: editable,
        decoration: const InputDecoration(
          labelText: 'Identificador anónimo de quien escribe',
        ),
      ),
      TextField(
        controller: _noteText,
        enabled: editable,
        maxLength: researchNoteMaxLength,
        onChanged: (_) => setState(() {}),
        decoration: InputDecoration(
          labelText: 'Nota breve',
          errorText: problem,
        ),
      ),
      Wrap(
        spacing: 12,
        children: [
          FilledButton(
            onPressed: editable && problem == null ? _saveNote : null,
            child: Text(
              _correcting == null ? 'Añadir nota' : 'Guardar corrección',
            ),
          ),
          if (_correcting != null) ...[
            OutlinedButton(
              onPressed: editable ? () => _saveNote(retract: true) : null,
              child: const Text('Retirar nota'),
            ),
            TextButton(
              onPressed: () => setState(() => _correcting = null),
              child: const Text('Cancelar'),
            ),
          ],
        ],
      ),
    ];
  }
}

/// Guía breve de los seis targets y de la escala.
class _TargetGuide extends StatelessWidget {
  const _TargetGuide();

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return ExpansionTile(
      title: const Text('Guía de los seis targets'),
      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(guideRelevanceQuestion),
        const Text(guideUrgencyQuestion),
        const SizedBox(height: 4),
        const Text(guideIndependence),
        const SizedBox(height: 8),
        for (final level in guideLevels)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text(
              '${level.value.toStringAsFixed(2)} ${level.name}: '
              'relevancia — ${level.relevance} Urgencia — ${level.urgency}',
            ),
          ),
        const SizedBox(height: 8),
        for (final channel in guideChannels) ...[
          Text(
            '${channel.title} (${channel.targets.join(', ')})',
            style: text.titleSmall,
          ),
          Text(channel.covers),
          for (var i = 0; i < guideLevels.length; i++)
            Text(
              '${guideLevels[i].value.toStringAsFixed(2)}: ${channel.examples[i]}',
            ),
          const SizedBox(height: 6),
        ],
        const Text(guideZeroRule),
        const SizedBox(height: 4),
        const Text(guideNoShortcuts),
      ],
    );
  }
}

/// Evidencia de apoyo de un intervalo: resumen, cambios, notas y el detalle
/// fila por fila. Solo lectura; nunca sugiere valores.
class _EvidencePanel extends StatelessWidget {
  const _EvidencePanel({super.key, required this.evidence, this.onOpened});
  final SegmentEvidence evidence;

  /// Siempre empieza cerrado: primero la impresión propia, después la
  /// evidencia (opcional) y luego la confirmación. Avisa cuando alguien la
  /// abre, para registrar `evidence_consulted`.
  final VoidCallback? onOpened;

  @override
  Widget build(BuildContext context) {
    final e = evidence;
    final ok = e.okFraction.entries
        .map((s) => '${s.key} ${(s.value * 100).round()} %')
        .join(' · ');
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 8),
      child: ExpansionTile(
        onExpansionChanged: (open) {
          if (open) onOpened?.call();
        },
        title: Text(
          'Evidencia ${formatSessionTime(e.startRelativeUs)}–'
          '${formatSessionTime(e.endRelativeUs)} · ${e.records.length} registros',
        ),
        subtitle: const Text(evidenceDisclaimer),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Fuentes con datos: $ok'),
          const SizedBox(height: 6),
          if (e.notes.isNotEmpty) ...[
            const Text('Notas del observador:'),
            for (final n in e.notes) Text('• ${n.text}'),
            const SizedBox(height: 6),
          ],
          Text(
            e.changes.isEmpty
                ? 'Sin cambios entre registros consecutivos.'
                : 'Cambios durante el intervalo:',
          ),
          for (final c in e.changes) Text('${c.time}  ${c.description}'),
          ExpansionTile(
            title: const Text('Detalle por registro'),
            tilePadding: EdgeInsets.zero,
            expandedCrossAxisAlignment: CrossAxisAlignment.start,
            children: [for (final r in e.records) Text(_describe(r))],
          ),
        ],
      ),
    );
  }

  static String _describe(RecordEvidence r) {
    String flag(bool? v) => v == null ? '–' : (v ? 'sí' : 'no');
    final parts = <String>[
      r.time,
      r.objects.isEmpty
          ? 'objetos: ninguno registrado'
          : 'objetos: ${r.objects.map((o) => o.describe).join('; ')}',
      if (r.referenceLabel != null)
        'mayor: ${r.referenceLabel} (${r.referenceRegion})',
      if (r.depth case final d?)
        'proximidad relativa I/F/D ${d.map((v) => v.toStringAsFixed(2)).join('/')}',
      if (r.surfaces.isNotEmpty)
        'entorno: ${r.surfaces.entries.map((s) => '${s.key} (${s.value.join(', ')})').join('; ')}',
      'navegación activa ${flag(r.navigationActive)}, ruta ${flag(r.routeAvailable)}, '
          'GPS utilizable ${flag(r.gpsUsable)}'
          '${r.direction == null ? '' : ', siguiente punto ${r.direction}'}'
          '${r.nextManeuverMeters == null ? '' : ', maniobra ~${r.nextManeuverMeters} m'}',
      'estados: ${r.statuses.entries.map((s) => '${s.key} ${s.value}').join(', ')}',
    ];
    return parts.join(' · ');
  }
}
