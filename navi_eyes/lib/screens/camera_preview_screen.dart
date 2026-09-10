import 'dart:async';
import 'dart:ui' as ui;

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/detected_object.dart';
import '../config/detection_config.dart';
import '../localization/detection_labels_es.dart';
import '../services/camera/camera_service.dart';
import '../services/detection/object_detection_service.dart';

class CameraPreviewScreen extends StatefulWidget {
  const CameraPreviewScreen({super.key});

  @override
  State<CameraPreviewScreen> createState() => _CameraPreviewScreenState();
}

class _CameraPreviewScreenState extends State<CameraPreviewScreen>
    with WidgetsBindingObserver {
  late final CameraService _cameraService;
  late final ObjectDetectionService _detectionService;
  final ValueNotifier<DetectionResult?> _detectionResult = ValueNotifier(null);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _detectionService = ObjectDetectionService();
    _cameraService = CameraService()..addListener(_onCameraChanged);
    _cameraService.initialize(onFrame: _onFrame);
  }

  Future<void> _onFrame(CameraImage image) async {
    final controller = _cameraService.controller;
    if (controller == null) return;
    final result = await _detectionService.detect(
      image,
      rotationDegrees: _cameraImageRotation(controller),
    );
    if (result != null && mounted) {
      _detectionResult.value = result;
      if (result.debugRgbFrame case final bytes?) {
        final rgba = Uint8List(320 * 320 * 4);
        for (var source = 0, target = 0; source < bytes.length; source += 3) {
          rgba[target++] = bytes[source];
          rgba[target++] = bytes[source + 1];
          rgba[target++] = bytes[source + 2];
          rgba[target++] = 255;
        }
        ui.decodeImageFromPixels(
          rgba,
          320,
          320,
          ui.PixelFormat.rgba8888,
          _showDebugInputFrame,
        );
      }
    }
  }

  void _showDebugInputFrame(ui.Image image) {
    if (!mounted) {
      image.dispose();
      return;
    }
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('DEBUG · Tensor RGB 320×320'),
        content: AspectRatio(
          aspectRatio: 1,
          child: RawImage(image: image, fit: BoxFit.contain),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cerrar'),
          ),
        ],
      ),
    ).whenComplete(image.dispose);
  }

  int _cameraImageRotation(CameraController controller) {
    const orientationDegrees = <DeviceOrientation, int>{
      DeviceOrientation.portraitUp: 0,
      DeviceOrientation.landscapeLeft: 90,
      DeviceOrientation.portraitDown: 180,
      DeviceOrientation.landscapeRight: 270,
    };
    final deviceDegrees =
        orientationDegrees[controller.value.deviceOrientation] ?? 0;
    final sensorDegrees = controller.description.sensorOrientation;
    if (controller.description.lensDirection == CameraLensDirection.front) {
      return (sensorDegrees + deviceDegrees) % 360;
    }
    return (sensorDegrees - deviceDegrees + 360) % 360;
  }

  void _onCameraChanged() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _cameraService.suspend();
    } else if (state == AppLifecycleState.resumed) {
      _cameraService.resume();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _cameraService.removeListener(_onCameraChanged);
    _detectionResult.dispose();
    unawaited(_shutdown());
    super.dispose();
  }

  Future<void> _shutdown() async {
    // Primero deja de entregar CameraImage; el intérprete se cierra después de
    // que una inferencia activa haya terminado.
    await _cameraService.close();
    _cameraService.dispose();
    _detectionService.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Vista previa de cámara')),
      body: SafeArea(
        child: Semantics(
          label: 'Herramienta de desarrollo para comprobar la cámara trasera.',
          explicitChildNodes: true,
          child: _buildContent(),
        ),
      ),
    );
  }

  Widget _buildContent() {
    switch (_cameraService.status) {
      case CameraServiceStatus.idle:
      case CameraServiceStatus.initializing:
        return Center(
          child: Semantics(
            liveRegion: true,
            label: 'Iniciando cámara trasera.',
            child: const CircularProgressIndicator(),
          ),
        );
      case CameraServiceStatus.ready:
        final controller = _cameraService.controller!;
        return Column(
          children: [
            Expanded(
              child: _CameraViewport(
                controller: controller,
                resultListenable: _detectionResult,
              ),
            ),
            if (DetectionConfig.showDevelopmentOverlay)
              ExcludeSemantics(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: ValueListenableBuilder<DetectionResult?>(
                    valueListenable: _detectionResult,
                    builder: (context, result, child) => Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          _metricsText(result),
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (kDebugMode)
                          TextButton.icon(
                            onPressed: _detectionService.requestDebugInputFrame,
                            icon: const Icon(Icons.bug_report),
                            label: const Text('Ver tensor RGB'),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        );
      case CameraServiceStatus.permissionDenied:
      case CameraServiceStatus.unavailable:
      case CameraServiceStatus.error:
        return _CameraErrorView(
          message:
              _cameraService.errorMessage ?? 'La cámara no está disponible.',
          onRetry: _cameraService.initialize,
        );
    }
  }

  String _metricsText(DetectionResult? result) {
    if (result == null) return 'Cargando modelo y esperando detecciones…';
    return 'TFLite: ${result.metrics.tflite.inMilliseconds} ms · '
        'Pipeline: ${result.metrics.total.inMilliseconds} ms\n'
        'Rate: ${result.inferencesPerSecond.clamp(0, double.infinity).toStringAsFixed(1)} inf/s · '
        'Objetos: ${result.objects.length}';
  }
}

class _CameraViewport extends StatelessWidget {
  const _CameraViewport({
    required this.controller,
    required this.resultListenable,
  });

  final CameraController controller;
  final ValueListenable<DetectionResult?> resultListenable;

  @override
  Widget build(BuildContext context) {
    final landscape =
        controller.value.deviceOrientation == DeviceOrientation.landscapeLeft ||
        controller.value.deviceOrientation == DeviceOrientation.landscapeRight;
    final displayAspect = landscape
        ? controller.value.aspectRatio
        : 1 / controller.value.aspectRatio;
    const referenceHeight = 1000.0;
    return ExcludeSemantics(
      child: ClipRect(
        child: SizedBox.expand(
          child: FittedBox(
            fit: BoxFit.cover,
            alignment: Alignment.center,
            child: SizedBox(
              width: referenceHeight * displayAspect,
              height: referenceHeight,
              child: CameraPreview(
                controller,
                child: ValueListenableBuilder<DetectionResult?>(
                  valueListenable: resultListenable,
                  builder: (context, result, child) => CustomPaint(
                    painter: _DetectionOverlayPainter(
                      DetectionConfig.showDevelopmentOverlay
                          ? result?.objects ?? const []
                          : const [],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DetectionOverlayPainter extends CustomPainter {
  const _DetectionOverlayPainter(this.objects);

  final List<DetectedObject> objects;

  @override
  void paint(Canvas canvas, Size size) {
    final boxPaint = Paint()
      ..color = const Color(0xFFFFD600)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3;
    for (final object in objects) {
      final box = Rect.fromLTRB(
        object.boundingBox.left * size.width,
        object.boundingBox.top * size.height,
        object.boundingBox.right * size.width,
        object.boundingBox.bottom * size.height,
      );
      canvas.drawRect(box, boxPaint);
      final label =
          '${spanishLabel(object.label)} '
          '${(object.confidence * 100).round()}% '
          '${spanishHorizontalPosition(object.horizontalPosition)}';
      final textPainter = TextPainter(
        text: TextSpan(
          text: label,
          style: const TextStyle(
            color: Colors.black,
            backgroundColor: Color(0xE6FFD600),
            fontSize: 14,
            fontWeight: FontWeight.bold,
          ),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout(maxWidth: size.width);
      final labelTop = (box.top - textPainter.height).clamp(0.0, size.height);
      textPainter.paint(canvas, Offset(box.left, labelTop));
    }
  }

  @override
  bool shouldRepaint(covariant _DetectionOverlayPainter oldDelegate) =>
      oldDelegate.objects != objects;
}

class _CameraErrorView extends StatelessWidget {
  const _CameraErrorView({required this.message, required this.onRetry});

  final String message;
  final Future<void> Function({CameraFrameHandler? onFrame}) onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Semantics(
              liveRegion: true,
              child: Text(
                message,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 18),
              ),
            ),
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: () => onRetry(),
              icon: const Icon(Icons.refresh),
              label: const Text('Reintentar cámara'),
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(64),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
