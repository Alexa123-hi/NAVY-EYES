import 'dart:async';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';

typedef CameraFrameHandler = FutureOr<void> Function(CameraImage image);

enum CameraServiceStatus {
  idle,
  initializing,
  ready,
  permissionDenied,
  unavailable,
  error,
}

class CameraService extends ChangeNotifier {
  CameraController? _controller;
  CameraFrameHandler? _frameHandler;
  CameraServiceStatus _status = CameraServiceStatus.idle;
  String? _errorMessage;
  bool _isProcessingFrame = false;
  bool _acceptFrames = false;
  bool _loggedFrameFormat = false;
  bool _isDisposed = false;
  int _initializationId = 0;

  CameraController? get controller => _controller;
  CameraServiceStatus get status => _status;
  String? get errorMessage => _errorMessage;
  bool get isReady =>
      _status == CameraServiceStatus.ready &&
      (_controller?.value.isInitialized ?? false);

  Future<void> initialize({CameraFrameHandler? onFrame}) async {
    if (_status == CameraServiceStatus.initializing || isReady) return;
    if (onFrame != null) _frameHandler = onFrame;
    final initializationId = ++_initializationId;
    _setState(CameraServiceStatus.initializing);

    try {
      final cameras = await availableCameras();
      final backCameras = cameras.where(
        (camera) => camera.lensDirection == CameraLensDirection.back,
      );
      if (backCameras.isEmpty) {
        _setState(
          CameraServiceStatus.unavailable,
          'No se encontró una cámara trasera disponible.',
        );
        return;
      }

      final newController = CameraController(
        backCameras.first,
        ResolutionPreset.medium,
        enableAudio: false,
        imageFormatGroup: ImageFormatGroup.yuv420,
      );
      await newController.initialize();
      if (_isDisposed || initializationId != _initializationId) {
        await newController.dispose();
        return;
      }

      _controller = newController;
      if (kDebugMode) {
        debugPrint(
          'NAVI-EYES.Camera: preset=medium, previewSize='
          '${newController.value.previewSize}, sensorOrientation='
          '${newController.description.sensorOrientation}°, format=yuv420',
        );
      }
      await _startImageStream();
      _setState(CameraServiceStatus.ready);
    } on CameraException catch (error) {
      if (_isDisposed || initializationId != _initializationId) return;
      await _releaseController();
      if (_isPermissionError(error.code)) {
        _setState(
          CameraServiceStatus.permissionDenied,
          'El permiso de cámara fue denegado. Actívalo en los ajustes de Android.',
        );
      } else {
        _setState(CameraServiceStatus.error, _cameraErrorMessage(error));
      }
    } catch (_) {
      if (_isDisposed || initializationId != _initializationId) return;
      await _releaseController();
      _setState(CameraServiceStatus.error, 'No fue posible iniciar la cámara.');
    }
  }

  Future<void> resume() => initialize(onFrame: _frameHandler);

  Future<void> suspend() async {
    _initializationId++;
    await _releaseController();
    _setState(CameraServiceStatus.idle);
  }

  Future<void> _startImageStream() async {
    final currentController = _controller;
    if (currentController == null ||
        currentController.value.isStreamingImages) {
      return;
    }

    _acceptFrames = true;
    await currentController.startImageStream((image) async {
      final handler = _frameHandler;
      if (!_acceptFrames || handler == null || _isProcessingFrame) return;
      if (!_loggedFrameFormat && kDebugMode) {
        _loggedFrameFormat = true;
        debugPrint(
          'NAVI-EYES.Camera: frame=${image.width}x${image.height}, '
          'format=${image.format.group}, planes=${image.planes.length}, '
          'bytesPerRow=${image.planes.map((plane) => plane.bytesPerRow).toList()}, '
          'bytesPerPixel=${image.planes.map((plane) => plane.bytesPerPixel).toList()}, '
          'planeBytes=${image.planes.map((plane) => plane.bytes.length).toList()}',
        );
      }
      _isProcessingFrame = true;
      try {
        await handler(image);
      } finally {
        _isProcessingFrame = false;
      }
    });
  }

  Future<void> _releaseController() async {
    final oldController = _controller;
    _controller = null;
    _acceptFrames = false;
    if (oldController == null) return;
    try {
      if (oldController.value.isStreamingImages) {
        await oldController.stopImageStream();
      }
    } on CameraException {
      // Android puede cerrar la cámara antes de que la aplicación se suspenda.
    }
    await oldController.dispose();
  }

  Future<void> close() async {
    if (_isDisposed) return;
    _isDisposed = true;
    _initializationId++;
    await _releaseController();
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
    if (!_isDisposed) notifyListeners();
  }

  @override
  void dispose() {
    unawaited(close());
    super.dispose();
  }
}
