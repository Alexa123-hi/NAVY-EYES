import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/navigation/navigation_coordinator.dart';
import '../services/research/research_controller.dart';
import '../services/research/research_events.dart';
import '../services/research/research_export.dart';
import '../services/research/research_note.dart';
import '../services/research/research_scenarios.dart';
import '../services/research/research_store.dart';
import '../services/research/research_voice_pause.dart';
import '../services/research/timed_capture.dart';
import '../services/traffic_light/traffic_light_field_recorder.dart';
import '../services/voice/voice_assistant.dart';
import 'camera_preview_screen.dart';
import 'navigation_screen.dart';
import 'research_annotation_screen.dart';

import '../widgets/voice_screen.dart';

class ResearchScreen extends StatefulWidget {
  const ResearchScreen({super.key, this.store});
  final ResearchStore? store;
  @override
  State<ResearchScreen> createState() => _ResearchScreenState();
}

class _ResearchScreenState extends State<ResearchScreen>
    with WidgetsBindingObserver {
  ResearchController? _controller;
  NavigationCoordinator? _navigation;
  void Function()? _detach;
  final _scenario = TextEditingController(),
      _group = TextEditingController(),
      _duration = TextEditingController(text: '${TimedCapture.defaultSeconds}');
  bool _consent = false, _creating = false, _leaving = false;
  String? _message;
  List<ResearchSession> _sessions = [];
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _initialize();
  }

  Future<void> _initialize() async {
    try {
      final store = widget.store ?? await ResearchStore.privateAndroid();
      if (!mounted) return;
      final voice = VoiceScope.read(context);
      setState(
        () => _controller = ResearchController(
          store,
          voicePause: voice == null ? null : AssistantVoicePause(voice),
        ),
      );
      await _reload();
    } catch (_) {
      if (mounted) {
        setState(
          () =>
              _message = 'Almacenamiento privado no disponible. No se grabará.',
        );
      }
    }
  }

  Future<void> _reload() async {
    try {
      final sessions = await _controller!.store.sessions();
      if (mounted) setState(() => _sessions = sessions);
    } catch (_) {
      if (mounted) {
        setState(
          () => _message =
              'No se pudieron leer las sesiones. No se descartan archivos.',
        );
      }
    }
  }

  /// Llena escenario y grupo con la tabla del piloto; se pueden editar.
  void _applyScenario(ResearchScenario s) {
    setState(() {
      _scenario.text = nextScenarioId(
        s.prefix,
        _sessions.map((x) => x.scenarioId),
      );
      _group.text = s.group;
      _duration.text = '${s.captureSeconds ?? TimedCapture.defaultSeconds}';
    });
  }

  Future<void> _create() async {
    if (!_consent) return;
    setState(() => _creating = true);
    try {
      _detach?.call();
      _detach = null;
      if (_navigation != null) {
        await _navigation!.stopNavigation();
        _navigation!.dispose();
        _navigation = null;
      }
      await _controller!.createSession(
        scenarioId: _scenario.text.trim(),
        leakageGroupId: _group.text.trim(),
      );
      _navigation = NavigationCoordinator();
      _detach = _controller!.trace!.attachNavigation(_navigation!);
      await _reload();
    } on ExclusiveModeError catch (e) {
      if (mounted) setState(() => _message = e.message);
    } catch (_) {
      if (mounted) {
        setState(
          () => _message =
              'No se creó la sesión: revisa scenario_id y grupo anónimos.',
        );
      }
    } finally {
      if (mounted) setState(() => _creating = false);
    }
  }

  Future<void> _start() async {
    try {
      await _controller!.start();
    } on ExclusiveModeError catch (e) {
      if (mounted) setState(() => _message = e.message);
    } catch (_) {
      if (mounted) setState(() => _message = 'No se pudo iniciar la captura.');
    }
  }

  Future<void> _stop([String reason = 'operator_stop']) async {
    await _controller?.stop(reason: reason);
    await _navigation?.stopNavigation();
    await _reload();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      unawaited(_stop('app_backgrounded'));
    }
  }

  Future<void> _leave() async {
    if (_creating || _controller?.state == ResearchCaptureState.starting) {
      return;
    }
    await _stop('host_closed');
    if (!mounted) return;
    setState(() => _leaving = true);
    Navigator.of(context).pop();
  }

  Future<void> _camera() async {
    if (_controller?.trace == null) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => _ResearchCamera(
          controller: _controller!,
          duration: _duration,
          onStart: _start,
          onStop: () => _stop(),
          onTimerDone: () => _stop('timer_complete'),
        ),
      ),
    );
  }

  /// Copia derivada y verificada para el dataset (sin tiempos absolutos ni
  /// notas). Queda en `no_backup/fusion_exports` de la app.
  Future<void> _export(ResearchSession session) async {
    final store = _controller!.store;
    try {
      final result = await ResearchExporter(
        store,
        ResearchExporter.besideStore(store),
      ).export(session.sessionId);
      if (!mounted) return;
      setState(
        () => _message =
            'Exportada y verificada: ${result.directory.uri.pathSegments.where((p) => p.isNotEmpty).last}. '
            'Copiar con: adb exec-out run-as com.navieyes.navi_eyes '
            'tar -c no_backup/fusion_exports > exports.tar',
      );
    } on StateError catch (e) {
      if (mounted) setState(() => _message = 'No se exportó: ${e.message}');
    } catch (_) {
      if (mounted) {
        setState(
          () => _message =
              'No se exportó: la sesión no está sellada, es de otro formato '
              'o su integridad no se pudo verificar.',
        );
      }
    }
  }

  /// Exporta de una vez las sesiones selladas sin exportación.
  Future<void> _exportAll() async {
    final store = _controller!.store;
    setState(() => _creating = true);
    try {
      final r = await ResearchExporter(
        store,
        ResearchExporter.besideStore(store),
      ).exportAllSealed();
      if (!mounted) return;
      setState(() => _message = describeBatchExport(r));
    } catch (_) {
      if (mounted) {
        setState(() => _message = 'No se pudieron leer las sesiones.');
      }
    } finally {
      if (mounted) setState(() => _creating = false);
    }
  }

  Future<void> _annotate(ResearchSession session) async {
    if (_controller!.active || _creating) return;
    await _navigation?.stopNavigation();
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ResearchAnnotationScreen(
          store: _controller!.store,
          sessionId: session.sessionId,
        ),
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _scenario.dispose();
    _group.dispose();
    _duration.dispose();
    _detach?.call();
    final navigation = _navigation;
    final controller = _controller;
    unawaited(() async {
      await controller?.close();
      await navigation?.stopNavigation();
      navigation?.dispose();
      controller?.dispose();
    }());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => VoiceScreenArea(
    name: 'Modo investigación',
    help:
        'Es una herramienta de investigación. Para salir, usa el botón atrás.',
    child: _content(context),
  );

  Widget _content(BuildContext context) => PopScope(
    canPop: _leaving,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) unawaited(_leave());
    },
    child: Scaffold(
      appBar: AppBar(title: const Text('Modo Investigación')),
      body: _controller == null
          ? Center(
              child: Text(_message ?? 'Preparando almacenamiento privado…'),
            )
          : AnimatedBuilder(
              animation: _controller!,
              builder: (context, _) {
                final c = _controller!;
                final terminal = [
                  ResearchCaptureState.stopped,
                  ResearchCaptureState.error,
                ].contains(c.state);
                return ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    const Text(
                      'Herramienta de investigación separada de la asistencia habitual. '
                      'Grabación desactivada por defecto. No almacena imágenes, audio, GPS, rutas ni búsquedas. '
                      'Configura y anota únicamente en reposo. NAVI-EYES es complementario.',
                    ),
                    if (_message != null)
                      Semantics(liveRegion: true, child: Text(_message!)),
                    Wrap(
                      spacing: 8,
                      children: [
                        for (final s in researchScenarios)
                          OutlinedButton(
                            onPressed: c.active || _creating
                                ? null
                                : () => _applyScenario(s),
                            child: Text(s.label),
                          ),
                      ],
                    ),
                    TextField(
                      controller: _scenario,
                      enabled: !c.active && !_creating,
                      decoration: const InputDecoration(
                        labelText: 'scenario_id obligatorio (anónimo)',
                      ),
                    ),
                    TextField(
                      controller: _group,
                      enabled: !c.active && !_creating,
                      decoration: const InputDecoration(
                        labelText:
                            'Grupo de escenarios correlacionados (anónimo)',
                      ),
                    ),
                    CheckboxListTile(
                      value: _consent,
                      onChanged: c.active || _creating
                          ? null
                          : (v) => setState(() => _consent = v ?? false),
                      title: const Text(
                        'Protocolo/consentimiento revisados; IDs sin datos personales',
                      ),
                    ),
                    FilledButton(
                      onPressed: !_consent || c.active || _creating
                          ? null
                          : _create,
                      child: const Text('Crear sesión de investigación'),
                    ),
                    if (_creating) const LinearProgressIndicator(),
                    if (c.session != null) ...[
                      Text(
                        'Sesión: ${c.session!.sessionId}\nEscenario: ${c.session!.scenarioId}',
                      ),
                      ResearchCaptureControls(
                        controller: c,
                        onStart: _start,
                        onStop: () => _stop(),
                      ),
                      OutlinedButton(
                        onPressed:
                            _creating ||
                                terminal ||
                                c.state == ResearchCaptureState.starting ||
                                c.state == ResearchCaptureState.stopping
                            ? null
                            : _camera,
                        child: const Text('Abrir cámara de investigación'),
                      ),
                      OutlinedButton(
                        onPressed:
                            _creating ||
                                terminal ||
                                c.state != ResearchCaptureState.ready
                            ? null
                            : () async {
                                await Navigator.of(context).push(
                                  MaterialPageRoute<void>(
                                    builder: (_) => NavigationScreen(
                                      coordinator: _navigation,
                                    ),
                                  ),
                                );
                              },
                        child: const Text(
                          'Configurar navegación antes de capturar',
                        ),
                      ),
                    ],
                    const Divider(),
                    const Text(
                      'Sesiones guardadas. Anotar solo después de detener la captura.',
                    ),
                    OutlinedButton(
                      onPressed: c.active || _creating ? null : _exportAll,
                      child: const Text('Exportar todas las sesiones selladas'),
                    ),
                    if (c.store.incompatibleSessions.isNotEmpty)
                      Text(
                        '${c.store.incompatibleSessions.length} sesión(es) de un '
                        'formato anterior no se listan ni se pueden anotar. '
                        'No se borraron.',
                      ),
                    for (final s in _sessions)
                      ListTile(
                        title: Text(s.scenarioId),
                        subtitle: Text(s.sessionId),
                        trailing: IconButton(
                          tooltip: 'Exportar sesión sellada',
                          icon: const Icon(Icons.ios_share),
                          onPressed: c.active || _creating
                              ? null
                              : () => _export(s),
                        ),
                        enabled: !c.active && !_creating,
                        onTap: () => _annotate(s),
                      ),
                  ],
                );
              },
            ),
    ),
  );
}

class ResearchCaptureControls extends StatelessWidget {
  const ResearchCaptureControls({
    super.key,
    required this.controller,
    required this.onStart,
    required this.onStop,
  });
  final ResearchController controller;
  final VoidCallback onStart, onStop;
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: controller,
    builder: (context, _) => Padding(
      padding: const EdgeInsets.all(8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Semantics(
            liveRegion: true,
            child: Text(
              'Captura: ${controller.state.name}. '
              'Registros escritos: ${controller.written}; aceptados: ${controller.accepted}; '
              'pendientes: ${controller.pending}; descartados: ${controller.dropped}.',
            ),
          ),
          if (controller.errorCode != null)
            Text('Error técnico: ${controller.errorCode}'),
          Wrap(
            spacing: 12,
            children: [
              FilledButton(
                onPressed: controller.state == ResearchCaptureState.ready
                    ? onStart
                    : null,
                child: const Text('Iniciar captura'),
              ),
              OutlinedButton(
                onPressed: controller.state == ResearchCaptureState.recording
                    ? onStop
                    : null,
                child: const Text('Detener captura'),
              ),
              OutlinedButton.icon(
                onPressed: controller.state == ResearchCaptureState.recording
                    ? () => _markNote(context)
                    : null,
                icon: const Icon(Icons.edit_note),
                label: const Text('Marcar nota'),
              ),
            ],
          ),
        ],
      ),
    ),
  );

  /// El instante se toma al tocar; luego el observador escribe la nota.
  Future<void> _markNote(BuildContext context) async {
    final atUs = controller.markNoteTime();
    if (atUs == null) return;
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _LiveNoteDialog(controller: controller, atUs: atUs),
    );
    if (saved == true && context.mounted) {
      ScaffoldMessenger.maybeOf(
        context,
      )?.showSnackBar(const SnackBar(content: Text('Nota guardada.')));
    }
  }
}

/// Nota breve del observador para el instante ya marcado.
class _LiveNoteDialog extends StatefulWidget {
  const _LiveNoteDialog({required this.controller, required this.atUs});
  final ResearchController controller;
  final int atUs;
  @override
  State<_LiveNoteDialog> createState() => _LiveNoteDialogState();
}

class _LiveNoteDialogState extends State<_LiveNoteDialog> {
  final _author = TextEditingController(), _text = TextEditingController();
  String? _error;
  bool _saving = false;

  @override
  void dispose() {
    _author.dispose();
    _text.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.controller.saveLiveNote(
        atUs: widget.atUs,
        authorId: _author.text.trim(),
        text: _text.text,
      );
      if (mounted) Navigator.of(context).pop(true);
    } on ArgumentError catch (e) {
      setState(() => _error = '${e.message}');
    } catch (_) {
      setState(() => _error = 'No se guardó la nota.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final problem = _text.text.trim().isEmpty
        ? null
        : noteTextProblem(_text.text);
    return AlertDialog(
      title: const Text('Nota del observador'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text(
            'Lo que ocurrió, en una frase. Es evidencia de apoyo, no una '
            'etiqueta. Sin direcciones, lugares, nombres ni números.',
          ),
          TextField(
            controller: _author,
            decoration: const InputDecoration(
              labelText: 'Identificador anónimo del observador',
            ),
          ),
          TextField(
            controller: _text,
            autofocus: true,
            maxLength: researchNoteMaxLength,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: 'Nota',
              errorText: problem ?? _error,
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(false),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          onPressed: _saving || problem != null || _text.text.trim().isEmpty
              ? null
              : _save,
          child: const Text('Guardar'),
        ),
      ],
    );
  }
}

/// Resumen de una exportación en lote.
String describeBatchExport(ResearchBatchExport r) => [
  'Exportadas: ${r.exported.length}. Ya estaban: ${r.alreadyExported.length}.',
  if (r.outdated.isNotEmpty)
    'Exportadas antes de terminar de anotar (no se sobrescriben): '
        '${r.outdated.join(', ')}.',
  if (r.notSealed.isNotEmpty) 'Sin sellar: ${r.notSealed.join(', ')}.',
  if (r.failed.isNotEmpty) 'Fallaron: ${r.failed.join(', ')}.',
  if (r.exported.isNotEmpty)
    'Copiar con: adb exec-out run-as com.navieyes.navi_eyes '
        'tar -c no_backup/fusion_exports > exports.tar',
].join(' ');

/// Tecla de bajar volumen durante la captura: marca genérica. Fuera de la
/// captura no se toca y el volumen funciona como siempre.
bool handleResearchVolumeKey(KeyEvent event, ResearchController controller) {
  if (event.logicalKey != LogicalKeyboardKey.audioVolumeDown ||
      controller.state != ResearchCaptureState.recording) {
    return false;
  }
  if (event is KeyDownEvent) {
    controller.markEvent(
      ResearchEventLabel.generic,
      source: ResearchEventSource.volumeKey,
    );
    unawaited(HapticFeedback.lightImpact());
  }
  return true;
}

/// Duración, cuenta regresiva y tiempo restante de la captura con temporizador.
class ResearchTimedPanel extends StatelessWidget {
  const ResearchTimedPanel({
    super.key,
    required this.timed,
    required this.controller,
    required this.duration,
  });
  final TimedCapture timed;
  final ResearchController controller;
  final TextEditingController duration;

  void _begin(BuildContext context) {
    final seconds = int.tryParse(duration.text.trim());
    try {
      timed.begin(seconds ?? 0);
    } on ArgumentError catch (e) {
      ScaffoldMessenger.maybeOf(
        context,
      )?.showSnackBar(SnackBar(content: Text('${e.message}')));
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([timed, controller]),
    builder: (context, _) {
      final text = Theme.of(context).textTheme;
      return switch (timed.phase) {
        TimedCapturePhase.countdown => Column(
          children: [
            Semantics(
              liveRegion: true,
              child: Text(
                'Empieza en ${timed.remaining}',
                style: text.headlineMedium,
              ),
            ),
            TextButton(
              onPressed: timed.cancelCountdown,
              child: const Text('Cancelar'),
            ),
          ],
        ),
        TimedCapturePhase.running => Semantics(
          liveRegion: true,
          child: Text('Quedan ${timed.remaining} s', style: text.headlineSmall),
        ),
        TimedCapturePhase.finished => Semantics(
          liveRegion: true,
          child: Text('Captura terminada y sellada.', style: text.titleMedium),
        ),
        TimedCapturePhase.idle
            when controller.state == ResearchCaptureState.ready =>
          Row(
            children: [
              SizedBox(
                width: 120,
                child: TextField(
                  controller: duration,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Segundos'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton(
                  onPressed: () => _begin(context),
                  child: const Text('Iniciar con temporizador'),
                ),
              ),
            ],
          ),
        _ => const SizedBox.shrink(),
      };
    },
  );
}

/// Botones grandes para marcar eventos. Solo guardan tiempo y etiqueta: no son
/// etiquetas de entrenamiento.
class ResearchMarkerPanel extends StatelessWidget {
  const ResearchMarkerPanel({super.key, required this.controller});
  final ResearchController controller;

  static const labels = [
    ResearchEventLabel.door,
    ResearchEventLabel.stairs,
    ResearchEventLabel.obstacle,
    ResearchEventLabel.vehicle,
    ResearchEventLabel.person,
    ResearchEventLabel.turn,
    ResearchEventLabel.curb,
  ];

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: controller,
    builder: (context, _) {
      final recording = controller.state == ResearchCaptureState.recording;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Marcadores: ${controller.eventsMarked}. '
            'Bajar volumen = marca genérica.',
          ),
          LayoutBuilder(
            builder: (context, box) {
              const gap = 6.0;
              final width = (box.maxWidth - 3 * gap) / 4;
              return Wrap(
                spacing: gap,
                runSpacing: gap,
                children: [
                  for (final label in labels)
                    SizedBox(
                      width: width,
                      height: 56,
                      child: FilledButton.tonal(
                        style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 2),
                        ),
                        onPressed: recording
                            ? () {
                                controller.markEvent(label);
                                unawaited(HapticFeedback.lightImpact());
                              }
                            : null,
                        child: Text(
                          label.display,
                          textAlign: TextAlign.center,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      );
    },
  );
}

class _ResearchCamera extends StatefulWidget {
  const _ResearchCamera({
    required this.controller,
    required this.duration,
    required this.onStart,
    required this.onStop,
    required this.onTimerDone,
  });
  final ResearchController controller;
  final TextEditingController duration;
  final Future<void> Function() onStart;
  final Future<void> Function() onStop;
  final Future<void> Function() onTimerDone;
  @override
  State<_ResearchCamera> createState() => _ResearchCameraState();
}

class _ResearchCameraState extends State<_ResearchCamera> {
  bool _leaving = false;
  late final TimedCapture _timed;

  @override
  void initState() {
    super.initState();
    _timed = TimedCapture(
      start: widget.onStart,
      stop: widget.onTimerDone,
      isRecording: () =>
          widget.controller.state == ResearchCaptureState.recording,
      cue: _cue,
    );
    HardwareKeyboard.instance.addHandler(_onKey);
  }

  bool _onKey(KeyEvent event) =>
      handleResearchVolumeKey(event, widget.controller);

  void _cue(TimedCaptureCue cue) {
    if (cue == TimedCaptureCue.tick) {
      unawaited(HapticFeedback.selectionClick());
      return;
    }
    unawaited(HapticFeedback.heavyImpact());
    unawaited(SystemSound.play(SystemSoundType.alert));
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    _timed.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: _leaving,
    onPopInvokedWithResult: (popped, _) async {
      if (popped) return;
      await widget.onStop();
      if (!context.mounted) return;
      setState(() => _leaving = true);
      Navigator.of(context).pop();
    },
    child: Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: CameraPreviewScreen(
                fusionTrace: widget.controller.trace,
                hazardTrace: widget.controller,
              ),
            ),
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * 0.5,
              ),
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ResearchTimedPanel(
                      timed: _timed,
                      controller: widget.controller,
                      duration: widget.duration,
                    ),
                    ResearchMarkerPanel(controller: widget.controller),
                    ResearchCaptureControls(
                      controller: widget.controller,
                      onStart: widget.onStart,
                      onStop: widget.onStop,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
