import 'dart:async';
import 'package:flutter/material.dart';
import '../services/navigation/navigation_coordinator.dart';
import '../services/research/research_controller.dart';
import '../services/research/research_store.dart';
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
  final _scenario = TextEditingController(), _group = TextEditingController();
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
      setState(() => _controller = ResearchController(store));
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
          onStart: _start,
          onStop: () => _stop(),
        ),
      ),
    );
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
                    for (final s in _sessions)
                      ListTile(
                        title: Text(s.scenarioId),
                        subtitle: Text(s.sessionId),
                        trailing: const Icon(Icons.edit_note),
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
            ],
          ),
        ],
      ),
    ),
  );
}

class _ResearchCamera extends StatefulWidget {
  const _ResearchCamera({
    required this.controller,
    required this.onStart,
    required this.onStop,
  });
  final ResearchController controller;
  final VoidCallback onStart;
  final Future<void> Function() onStop;
  @override
  State<_ResearchCamera> createState() => _ResearchCameraState();
}

class _ResearchCameraState extends State<_ResearchCamera> {
  bool _leaving = false;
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
            ResearchCaptureControls(
              controller: widget.controller,
              onStart: widget.onStart,
              onStop: widget.onStop,
            ),
          ],
        ),
      ),
    ),
  );
}
