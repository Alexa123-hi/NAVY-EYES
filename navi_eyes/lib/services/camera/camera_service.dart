import 'dart:async';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';

typedef CameraFrameHandler = FutureOr<void> Function(CameraImage image);

bool cameraResultBelongsToSession({
  required int frameGeneration,
  required int currentGeneration,
  required bool active,
}) => active && frameGeneration == currentGeneration;

enum CameraServiceStatus {
  idle,
  initializing,
  ready,
  stopping,
  permissionDenied,
  unavailable,
  error,
  disposed,
}

abstract interface class CameraSession {
  CameraController? get previewController;
  bool get isInitialized;
  bool get isStreamingImages;
  String get description;

  Future<void> initialize();
  Future<void> startImageStream(void Function(CameraImage image) onFrame);
  Future<void> stopImageStream();

  /// Enciende o apaga la linterna (el flash fijo) de la cámara.
  Future<void> setTorch(bool on);
  Future<void> dispose();
}

abstract interface class CameraSessionFactory {
  Future<CameraSession?> createBackCameraSession();
}

class PluginCameraSessionFactory implements CameraSessionFactory {
  const PluginCameraSessionFactory();

  @override
  Future<CameraSession?> createBackCameraSession() async {
    final cameras = await availableCameras();
    final backCameras = cameras.where(
      (camera) => camera.lensDirection == CameraLensDirection.back,
    );
    if (backCameras.isEmpty) return null;
    return _PluginCameraSession(
      CameraController(
        backCameras.first,
        ResolutionPreset.medium,
        enableAudio: false,
        imageFormatGroup: ImageFormatGroup.yuv420,
      ),
    );
  }
}

class _PluginCameraSession implements CameraSession {
  _PluginCameraSession(this.controller);

  final CameraController controller;

  @override
  CameraController get previewController => controller;
  @override
  bool get isInitialized => controller.value.isInitialized;
  @override
  bool get isStreamingImages => controller.value.isStreamingImages;
  @override
  String get description =>
      'preset=medium, previewSize=${controller.value.previewSize}, '
      'sensorOrientation=${controller.description.sensorOrientation}°, '
      'format=yuv420';
  @override
  Future<void> initialize() => controller.initialize();
  @override
  Future<void> startImageStream(void Function(CameraImage image) onFrame) =>
      controller.startImageStream(onFrame);
  @override
  Future<void> stopImageStream() => controller.stopImageStream();
  @override
  Future<void> setTorch(bool on) =>
      controller.setFlashMode(on ? FlashMode.torch : FlashMode.off);
  @override
  Future<void> dispose() => controller.dispose();
}

class CameraService extends ChangeNotifier {
  CameraService({CameraSessionFactory? sessionFactory})
    : _sessionFactory = sessionFactory ?? const PluginCameraSessionFactory();

  final CameraSessionFactory _sessionFactory;
  CameraSession? _session;
  CameraFrameHandler? _frameHandler;
  CameraServiceStatus _status = CameraServiceStatus.idle;
  String? _errorMessage;
  bool _acceptFrames = false;
  bool _loggedFrameFormat = false;
  bool _wantsRunning = false;
  bool _workerActive = false;
  bool _closed = false;
  int _generation = 0;
  Future<void> _lifecycleTask = Future<void>.value();
  Future<void>? _activeFrame;
  bool _torch = false;

  CameraController? get controller => _session?.previewController;
  CameraServiceStatus get status => _status;
  String? get errorMessage => _errorMessage;
  int get generation => _generation;
  bool get acceptsFrames => _acceptFrames && !_closed;
  bool get isReady =>
      _status == CameraServiceStatus.ready &&
      (_session?.isInitialized ?? false);

  /// La persona pidió la linterna. Sigue pedida al volver a la app (se
  /// enciende con la nueva sesión) y se apaga al cerrar la cámara.
  bool get torchOn => _torch;

  /// Enciende o apaga la linterna; `false` si el teléfono no lo permitió.
  Future<bool> setTorch(bool on) async {
    if (_closed) return false;
    final session = _session;
    if (session == null || !isReady) {
      _torch = on;
      notifyListeners();
      return true;
    }
    try {
      await session.setTorch(on);
    } on Object catch (error) {
      _log('torch error: $error');
      return false;
    }
    _torch = on;
    notifyListeners();
    return true;
  }

  Future<void> initialize({CameraFrameHandler? onFrame}) {
    if (onFrame != null) _frameHandler = onFrame;
    if (_closed) return Future<void>.value();
    if (_status == CameraServiceStatus.initializing) {
      _log('initialize ignored: already initializing');
      return _lifecycleTask;
    }
    if (_status == CameraServiceStatus.ready) {
      _log('initialize ignored: already running');
      return _lifecycleTask;
    }
    _wantsRunning = true;
    _generation++;
    return _ensureLifecycleWorker();
  }

  Future<void> resume() {
    if (_closed) return Future<void>.value();
    if (_status == CameraServiceStatus.ready) {
      _log('resume ignored: already running');
      return _lifecycleTask;
    }
    if (_wantsRunning) {
      _log('initialize ignored: already initializing');
      return _lifecycleTask;
    }
    // También cubre una suspensión ocurrida a mitad de la inicialización: la
    // sesión en curso queda obsoleta y el worker abre una nueva en lugar de
    // quedarse en `initializing` sin sesión.
    _wantsRunning = true;
    _generation++;
    return _ensureLifecycleWorker();
  }

  Future<void> suspend() {
    if (_closed) return _lifecycleTask;
    _wantsRunning = false;
    _acceptFrames = false;
    _generation++;
    return _ensureLifecycleWorker();
  }

  Future<void> close() {
    if (_closed) return _lifecycleTask;
    _closed = true;
    _wantsRunning = false;
    _acceptFrames = false;
    _generation++;
    return _ensureLifecycleWorker();
  }

  Future<void> _ensureLifecycleWorker() {
    if (_workerActive) return _lifecycleTask;
    _workerActive = true;
    _lifecycleTask = _driveLifecycle().whenComplete(() {
      _workerActive = false;
      if (_needsLifecycleWork) unawaited(_ensureLifecycleWorker());
    });
    return _lifecycleTask;
  }

  bool get _needsLifecycleWork =>
      (_wantsRunning && _session == null && !_closed) ||
      ((!_wantsRunning || _closed) && _session != null);

  Future<void> _driveLifecycle() async {
    while (true) {
      if ((!_wantsRunning || _closed) && _session != null) {
        await _stopCurrentSession();
        continue;
      }
      if (_wantsRunning && !_closed && _session == null) {
        await _initializeOneSession();
        continue;
      }
      if (_closed && _status != CameraServiceStatus.disposed) {
        _setState(CameraServiceStatus.disposed);
        _log('state=disposed');
      }
      return;
    }
  }

  Future<void> _initializeOneSession() async {
    final sessionGeneration = _generation;
    _setState(CameraServiceStatus.initializing);
    _log('state=initializing');
    CameraSession? newSession;
    try {
      newSession = await _sessionFactory.createBackCameraSession();
      if (newSession == null) {
        _wantsRunning = false;
        _setState(
          CameraServiceStatus.unavailable,
          'No se encontró una cámara trasera disponible.',
        );
        return;
      }
      await newSession.initialize();
      if (_isStale(sessionGeneration)) {
        await newSession.dispose();
        return;
      }
      _session = newSession;
      if (kDebugMode) debugPrint('NAVI-EYES.Camera: ${newSession.description}');
      await _startImageStream(newSession, sessionGeneration);
      if (_isStale(sessionGeneration)) return;
      _setState(CameraServiceStatus.ready);
      _log('state=running');
      if (_torch) {
        try {
          await newSession.setTorch(true);
        } on Object catch (error) {
          _log('torch error: $error');
        }
      }
    } on CameraException catch (error) {
      if (newSession != null && !identical(_session, newSession)) {
        await _safeDispose(newSession);
      }
      if (_isStale(sessionGeneration)) return;
      _wantsRunning = false;
      await _stopCurrentSession();
      if (_isPermissionError(error.code)) {
        _setState(
          CameraServiceStatus.permissionDenied,
          'El permiso de cámara fue denegado. Actívalo en los ajustes de Android.',
        );
      } else {
        _setState(CameraServiceStatus.error, _cameraErrorMessage(error));
      }
    } catch (error) {
      if (newSession != null && !identical(_session, newSession)) {
        await _safeDispose(newSession);
      }
      if (_isStale(sessionGeneration)) return;
      _wantsRunning = false;
      await _stopCurrentSession();
      _setState(
        CameraServiceStatus.error,
        'No fue posible iniciar la cámara: $error',
      );
    }
  }

  bool _isStale(int sessionGeneration) =>
      _closed || !_wantsRunning || sessionGeneration != _generation;

  Future<void> _startImageStream(
    CameraSession session,
    int sessionGeneration,
  ) async {
    if (session.isStreamingImages || _isStale(sessionGeneration)) return;
    _acceptFrames = true;
    await session.startImageStream((image) {
      if (!_acceptFrames ||
          sessionGeneration != _generation ||
          _closed ||
          _activeFrame != null) {
        return;
      }
      final handler = _frameHandler;
      if (handler == null) return;
      if (!_loggedFrameFormat && kDebugMode) {
        _loggedFrameFormat = true;
        debugPrint(
          'NAVI-EYES.Camera: frame=${image.width}x${image.height}, '
          'format=${image.format.group}, planes=${image.planes.length}',
        );
      }
      final frame = _runFrameHandler(handler, image);
      _activeFrame = frame;
      unawaited(
        frame.whenComplete(() {
          if (identical(_activeFrame, frame)) _activeFrame = null;
          if (sessionGeneration != _generation) _log('late frame ignored');
        }),
      );
    });
    _log('stream=start');
  }

  Future<void> _runFrameHandler(
    CameraFrameHandler handler,
    CameraImage image,
  ) async {
    try {
      await handler(image);
    } catch (error) {
      if (kDebugMode) {
        debugPrint('NAVI-EYES.CameraLifecycle: frame handler error: $error');
      }
    }
  }

  Future<void> _stopCurrentSession() async {
    final oldSession = _session;
    _session = null;
    _acceptFrames = false;
    if (oldSession == null) return;
    _setState(CameraServiceStatus.stopping);
    _log('state=stopping');
    try {
      if (oldSession.isStreamingImages) {
        await oldSession.stopImageStream();
        _log('stream=stop');
      }
    } on CameraException {
      // Android puede cerrar la superficie antes de notificar el lifecycle.
    }
    final activeFrame = _activeFrame;
    if (activeFrame != null) await activeFrame;
    await _safeDispose(oldSession);
    if (_closed) {
      _setState(CameraServiceStatus.disposed);
      _log('state=disposed');
    } else if (!_wantsRunning) {
      _setState(CameraServiceStatus.idle);
    }
  }

  Future<void> _safeDispose(CameraSession session) async {
    try {
      await session.dispose();
    } on CameraException {
      // El recurso ya puede haber sido liberado por Android.
    }
  }

  bool _isPermissionError(String code) =>
      code == 'CameraAccessDenied' ||
      code == 'CameraAccessDeniedWithoutPrompt' ||
      code == 'CameraAccessRestricted';

  String _cameraErrorMessage(CameraException error) {
    if (error.code == 'CameraAccessRestricted') {
      return 'El acceso a la cámara está restringido en este dispositivo.';
    }
    return 'Error de cámara (${error.code}). ${error.description ?? ''}'.trim();
  }

  void _setState(CameraServiceStatus newStatus, [String? message]) {
    _status = newStatus;
    _errorMessage = message;
    if (!_closed) notifyListeners();
  }

  void _log(String message) {
    if (kDebugMode) {
      debugPrint('NAVI-EYES.CameraLifecycle: generation=$_generation $message');
    }
  }

  @override
  void dispose() {
    unawaited(close());
    super.dispose();
  }
}
