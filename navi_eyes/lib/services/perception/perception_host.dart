import 'dart:async';

import 'package:flutter/widgets.dart';

import '../fusion/fusion_trace_collector.dart';
import '../hazard/hazard_alerts.dart';
import '../hazard/hazard_trace.dart';
import '../hazard/scene_narrator.dart';
import '../ocr/text_reader.dart';
import 'perception_engine.dart';
import 'scene_state.dart';

/// Crea el engine (inyectable en tests). Con trazas, para el modo
/// investigación.
typedef PerceptionEngineFactory =
    PerceptionEngine Function({
      FusionTraceCollector? fusionTrace,
      HazardTraceSink? hazardTrace,
    });

/// Dueño de la percepción de toda la app: un solo [PerceptionEngine]
/// compartido por las pantallas que lo necesitan, con *leases*.
///
/// - El primer lease abre la cámara y carga los modelos; los siguientes
///   reutilizan el mismo engine.
/// - Al soltar el último, el engine sigue vivo [releaseGrace] por si otra
///   pantalla lo pide enseguida (pasar de Explorar entorno a la navegación no
///   recarga cámara, YOLO, Depth ni SegFormer); después se cierra.
/// - Solo un lease muestra la vista previa ([previewLease]) y solo uno dice
///   avisos y narración ([speakerLease]): el último que lo pidió. Así nunca
///   hay dos `CameraPreview` sobre el mismo controlador ni anuncios dobles.
/// - El modo investigación (lease con trazas) recibe un engine propio con sus
///   trazas y, al soltarlo, se cierra en el acto: su semántica no cambia.
/// - Pausar o reanudar la app suspende o reanuda el engine.
class PerceptionHost extends ChangeNotifier with WidgetsBindingObserver {
  PerceptionHost({
    PerceptionEngineFactory? engineFactory,
    this.releaseGrace = defaultReleaseGrace,
    this.textReader,
    bool observeLifecycle = true,
  }) : _engineFactory = engineFactory ?? _defaultEngine,
       _observesLifecycle = observeLifecycle {
    if (observeLifecycle) WidgetsBinding.instance.addObserver(this);
  }

  static PerceptionEngine _defaultEngine({
    FusionTraceCollector? fusionTrace,
    HazardTraceSink? hazardTrace,
  }) => PerceptionEngine(fusionTrace: fusionTrace, hazardTrace: hazardTrace);

  /// Margen para que la pantalla siguiente tome la percepción sin reiniciarla.
  static const defaultReleaseGrace = Duration(seconds: 5);

  final PerceptionEngineFactory _engineFactory;
  final Duration releaseGrace;
  final bool _observesLifecycle;

  /// «Lee el texto» toma su frame del engine activo.
  final TextReader? textReader;

  final _leases = <PerceptionLease>[];
  PerceptionEngine? _engine;
  FusionTraceCollector? _engineTrace;
  HazardTraceSink? _engineHazard;
  VoidCallback? _detachTextReader;
  Timer? _closeTimer;
  bool _disposed = false;

  /// Cuántos engines se han creado (para comprobar que no se reinicia).
  @visibleForTesting
  int enginesCreated = 0;

  /// El engine activo (también durante el margen tras soltar el último
  /// lease); `null` si la percepción está cerrada.
  PerceptionEngine? get engine => _engine;

  bool get isActive => _engine != null;

  /// Hay al menos una pantalla usando la percepción.
  bool get isHeld => _leases.isNotEmpty;

  List<PerceptionLease> get leases => List.unmodifiable(_leases);

  /// La linterna de la cámara está encendida.
  bool get torchOn => _engine?.camera.torchOn ?? false;

  /// Enciende o apaga la linterna; `false` sin cámara o si el teléfono no lo
  /// permitió. Se apaga sola al cerrar la percepción.
  Future<bool> setTorch(bool on) async {
    final engine = _engine;
    if (engine == null) return false;
    final done = await engine.camera.setTorch(on);
    notifyListeners();
    return done;
  }

  /// La escena actual; `null` sin percepción.
  SceneState? get scene => _engine?.scene;

  /// El último lease que pidió mostrar la cámara.
  PerceptionLease? get previewLease => _lastWhere((lease) => lease.preview);

  /// El último lease autorizado a decir avisos (y, según su modo, semáforo y
  /// narración).
  PerceptionLease? get speakerLease =>
      _lastWhere((lease) => lease.speech != AutomaticSpeechMode.none);

  /// Quienes reciben todas las escenas además de las pantallas (p. ej. lo que
  /// la cámara dice por su cuenta). La percepción no habla: solo las entrega.
  final _sceneListeners = <SceneListener>[];

  void addSceneListener(SceneListener listener) =>
      _sceneListeners.add(listener);

  void removeSceneListener(SceneListener listener) =>
      _sceneListeners.remove(listener);

  PerceptionLease? _lastWhere(bool Function(PerceptionLease) test) {
    for (final lease in _leases.reversed) {
      if (test(lease)) return lease;
    }
    return null;
  }

  /// Pide la percepción. [preview]: la pantalla muestra la cámara; [speech]:
  /// qué puede decir la cámara sola mientras esta pantalla esté arriba. Con
  /// trazas (modo investigación) se usa un engine propio con ellas.
  PerceptionLease acquire(
    String owner, {
    bool preview = false,
    AutomaticSpeechMode speech = AutomaticSpeechMode.none,
    SceneNarratorConfig narratorConfig = const SceneNarratorConfig(),
    FusionTraceCollector? fusionTrace,
    HazardTraceSink? hazardTrace,
  }) {
    if (_disposed) throw StateError('PerceptionHost cerrado');
    _closeTimer?.cancel();
    _closeTimer = null;
    final research = fusionTrace != null || hazardTrace != null;
    if (_engine == null ||
        (research &&
            (!identical(_engineTrace, fusionTrace) ||
                !identical(_engineHazard, hazardTrace)))) {
      _replaceEngine(fusionTrace: fusionTrace, hazardTrace: hazardTrace);
    }
    final lease = PerceptionLease._(
      this,
      owner,
      preview: preview,
      speech: speech,
      narratorConfig: narratorConfig,
      research: research,
    );
    _leases.add(lease);
    _notifySoon();
    return lease;
  }

  /// Los leases se piden y se sueltan mientras se construye o se desmonta
  /// una pantalla, cuando no se puede redibujar otra: se avisa justo después.
  void _notifySoon() {
    if (_notifyScheduled) return;
    _notifyScheduled = true;
    scheduleMicrotask(() {
      _notifyScheduled = false;
      if (!_disposed) notifyListeners();
    });
  }

  bool _notifyScheduled = false;

  /// Mantiene la percepción solo si ya estaba activa (p. ej. la navegación
  /// mientras se busca el destino: sin cámara visible y, con
  /// [AutomaticSpeechMode.criticalOnly], solo avisos críticos). `null` si no
  /// había percepción: no se abre la cámara por esto.
  PerceptionLease? keepAlive(
    String owner, {
    AutomaticSpeechMode speech = AutomaticSpeechMode.none,
  }) => isActive ? acquire(owner, speech: speech) : null;

  void _release(PerceptionLease lease) {
    if (!_leases.remove(lease) || _disposed) return;
    if (lease.research) {
      // El modo investigación se lleva su engine al salir: las trazas no
      // siguen recibiendo frames después de cerrar la pantalla.
      if (_leases.isEmpty) {
        _closeEngine();
      } else {
        _replaceEngine();
      }
    } else if (_leases.isEmpty) {
      if (releaseGrace == Duration.zero) {
        _closeEngine();
      } else {
        _closeTimer = Timer(releaseGrace, () {
          _closeTimer = null;
          if (_leases.isEmpty) _closeEngine();
        });
      }
    }
    _notifySoon();
  }

  void _replaceEngine({
    FusionTraceCollector? fusionTrace,
    HazardTraceSink? hazardTrace,
  }) {
    _closeEngine(notify: false);
    final engine = _engine = _engineFactory(
      fusionTrace: fusionTrace,
      hazardTrace: hazardTrace,
    );
    enginesCreated++;
    _engineTrace = fusionTrace;
    _engineHazard = hazardTrace;
    engine
      ..onScene = _dispatch
      ..addListener(notifyListeners)
      ..start();
    _detachTextReader = textReader?.attachCamera(engine.captureOcrFrame);
  }

  void _closeEngine({bool notify = true}) {
    final engine = _engine;
    if (engine == null) return;
    _engine = null;
    _engineTrace = null;
    _engineHazard = null;
    _detachTextReader?.call();
    _detachTextReader = null;
    engine
      ..onScene = null
      ..removeListener(notifyListeners);
    // Primero deja de entregar CameraImage; los intérpretes se cierran
    // cuando termina una inferencia activa.
    unawaited(engine.close().whenComplete(engine.dispose));
    if (notify && !_disposed) _notifySoon();
  }

  void _dispatch(SceneState scene) {
    for (final lease in _leases.toList()) {
      lease.onScene?.call(scene);
    }
    for (final listener in _sceneListeners.toList()) {
      listener(scene);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // `inactive` no suspende la cámara: Android lo emite también mientras se
    // muestra un diálogo encima de la app (p. ej. el permiso de cámara la
    // primera vez), y suspender ahí interrumpía la inicialización en curso.
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _engine?.suspend();
    } else if (state == AppLifecycleState.resumed) {
      _engine?.resume();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _closeTimer?.cancel();
    _leases.clear();
    _closeEngine(notify: false);
    if (_observesLifecycle) WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}

/// El permiso de una pantalla para usar la percepción. Se suelta con
/// [release] (una vez; las siguientes no hacen nada).
class PerceptionLease {
  PerceptionLease._(
    this._host,
    this.owner, {
    required this.preview,
    required this.speech,
    required this.narratorConfig,
    required this.research,
  });

  final PerceptionHost _host;

  /// Quién lo pidió («explorar entorno», «navegación»…), para depurar.
  final String owner;
  final bool preview;

  /// Qué dice la cámara sola mientras este lease sea el que habla.
  final AutomaticSpeechMode speech;

  /// Ritmo de la narración de esta pantalla (más espaciado al navegar).
  SceneNarratorConfig narratorConfig;
  final bool research;

  /// Avisos y narración activos en esta pantalla («silencia los avisos»).
  bool alertsEnabled = true;

  /// Pide empezar de cero lo que dice la cámara (al activar o silenciar los
  /// avisos, como antes).
  void requestAnnouncementReset() => _announcementResets++;
  int get announcementResets => _announcementResets;
  int _announcementResets = 0;

  /// Se llama al emitir un aviso (peligro o semáforo) por este lease;
  /// [spoken] termina cuando acaba de sonar o lo cortan.
  void Function(HazardAlert alert, Future<void> spoken)? onAlert;

  /// Cada escena nueva (todas las pantallas que la usan la reciben).
  SceneListener? onScene;

  /// Puede decir avisos, semáforo y narración (no solo críticos).
  bool get automaticSpeech => speech != AutomaticSpeechMode.none;

  bool get released => _released;
  bool _released = false;

  /// El engine compartido (el mismo para todos los leases).
  PerceptionEngine get engine {
    final engine = _host.engine;
    if (_released || engine == null) {
      throw StateError('Lease de percepción soltado ($owner)');
    }
    return engine;
  }

  /// Esta pantalla es la que muestra la cámara.
  bool get showsPreview => !_released && identical(_host.previewLease, this);

  /// Esta pantalla es la que dice avisos y narración.
  bool get speaksAutomatically =>
      !_released && identical(_host.speakerLease, this);

  void release() {
    if (_released) return;
    _released = true;
    onScene = null;
    onAlert = null;
    _host._release(this);
  }
}

/// Qué puede decir la cámara por su cuenta mientras una pantalla está
/// arriba.
enum AutomaticSpeechMode {
  /// Nada (solo mantiene la percepción).
  none,

  /// Solo avisos críticos de peligro (buscando el destino, sin cámara
  /// visible): ni semáforo ni narración.
  criticalOnly,

  /// Avisos, semáforo y narración (Explorar entorno, la cámara de la ruta).
  full,
}

/// Da acceso al [PerceptionHost] de la app.
class PerceptionScope extends InheritedWidget {
  const PerceptionScope({super.key, required this.host, required super.child});

  final PerceptionHost host;

  static PerceptionHost? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<PerceptionScope>()?.host;

  @override
  bool updateShouldNotify(PerceptionScope oldWidget) =>
      !identical(host, oldWidget.host);
}
