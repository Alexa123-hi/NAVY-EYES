import 'dart:async';

import 'package:camera/camera.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:navi_eyes/services/camera/camera_service.dart';

void main() {
  test('la linterna pedida antes de abrir se enciende con la sesión y se '
      'apaga al pedirlo', () async {
    final session = _FakeSession();
    final service = CameraService(
      sessionFactory: _FakeFactory(() async => session),
    );
    expect(await service.setTorch(true), isTrue);
    expect(service.torchOn, isTrue);
    await service.initialize();
    expect(session.torchCalls, [true]);

    expect(await service.setTorch(false), isTrue);
    expect(service.torchOn, isFalse);
    expect(session.torchCalls, [true, false]);
    await service.close();
  });

  test('initialize concurrente crea e inicia una sola sesión', () async {
    final initializeGate = Completer<void>();
    final session = _FakeSession(initializeGate: initializeGate);
    final factory = _FakeFactory(() async => session);
    final service = CameraService(sessionFactory: factory);

    final first = service.initialize();
    final second = service.initialize();
    expect(factory.createCount, 1);
    expect(service.status, CameraServiceStatus.initializing);
    initializeGate.complete();
    await Future.wait([first, second]);

    expect(factory.createCount, 1);
    expect(session.initializeCount, 1);
    expect(session.startCount, 1);
    expect(service.status, CameraServiceStatus.ready);
    await service.close();
  });

  test('initialize y resume mientras running se ignoran', () async {
    final factory = _FakeFactory(() async => _FakeSession());
    final service = CameraService(sessionFactory: factory);
    await service.initialize();

    await Future.wait([
      service.initialize(),
      service.resume(),
      service.resume(),
    ]);

    expect(factory.createCount, 1);
    await service.close();
  });

  test('close doble libera la sesión exactamente una vez', () async {
    final session = _FakeSession();
    final service = CameraService(
      sessionFactory: _FakeFactory(() async => session),
    );
    await service.initialize();

    await Future.wait([service.close(), service.close()]);

    expect(session.stopCount, 1);
    expect(session.disposeCount, 1);
    expect(service.status, CameraServiceStatus.disposed);
  });

  test(
    'resume repetido después de suspend crea una sola sesión nueva',
    () async {
      final sessions = <_FakeSession>[];
      final factory = _FakeFactory(() async {
        final session = _FakeSession();
        sessions.add(session);
        return session;
      });
      final service = CameraService(sessionFactory: factory);
      await service.initialize();
      await service.suspend();

      await Future.wait([service.resume(), service.resume(), service.resume()]);

      expect(factory.createCount, 2);
      expect(sessions[0].disposeCount, 1);
      expect(sessions[1].startCount, 1);
      await service.close();
    },
  );

  test(
    'suspend durante la inicialización y resume terminan con la cámara lista',
    () async {
      // Reproduce el primer uso: el diálogo de permiso suspende la app
      // mientras `initialize` está pendiente.
      final firstGate = Completer<void>();
      final sessions = <_FakeSession>[];
      final factory = _FakeFactory(() async {
        final session = _FakeSession(
          initializeGate: sessions.isEmpty ? firstGate : null,
        );
        sessions.add(session);
        return session;
      });
      final service = CameraService(sessionFactory: factory);

      final starting = service.initialize();
      await Future<void>.delayed(Duration.zero);
      expect(service.status, CameraServiceStatus.initializing);
      unawaited(service.suspend());
      final resumed = service.resume();
      firstGate.complete();
      await Future.wait([starting, resumed]);
      await Future<void>.delayed(Duration.zero);

      expect(service.status, CameraServiceStatus.ready);
      expect(service.isReady, isTrue);
      expect(sessions.first.disposeCount, 1);
      expect(sessions.last.startCount, 1);
      await service.close();
    },
  );

  test('stopping y disposed dejan de aceptar frames inmediatamente', () async {
    final stopGate = Completer<void>();
    final session = _FakeSession(stopGate: stopGate);
    final service = CameraService(
      sessionFactory: _FakeFactory(() async => session),
    );
    await service.initialize();
    expect(service.acceptsFrames, isTrue);

    final stopping = service.suspend();
    expect(service.acceptsFrames, isFalse);
    await Future<void>.delayed(Duration.zero);
    expect(service.status, CameraServiceStatus.stopping);
    stopGate.complete();
    await stopping;
    expect(service.acceptsFrames, isFalse);

    await service.close();
    expect(service.acceptsFrames, isFalse);
  });

  test('un resultado de una generación anterior se ignora', () {
    expect(
      cameraResultBelongsToSession(
        frameGeneration: 3,
        currentGeneration: 4,
        active: true,
      ),
      isFalse,
    );
    expect(
      cameraResultBelongsToSession(
        frameGeneration: 4,
        currentGeneration: 4,
        active: false,
      ),
      isFalse,
    );
    expect(
      cameraResultBelongsToSession(
        frameGeneration: 4,
        currentGeneration: 4,
        active: true,
      ),
      isTrue,
    );
  });

  test('un error queda estable y no inicia un retry automático', () async {
    final factory = _FakeFactory(() async => throw StateError('camera failed'));
    final service = CameraService(sessionFactory: factory);

    await service.initialize();
    await Future<void>.delayed(Duration.zero);

    expect(factory.createCount, 1);
    expect(service.status, CameraServiceStatus.error);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(factory.createCount, 1);
    await service.close();
  });
}

class _FakeFactory implements CameraSessionFactory {
  _FakeFactory(this.create);

  final Future<CameraSession?> Function() create;
  int createCount = 0;

  @override
  Future<CameraSession?> createBackCameraSession() {
    createCount++;
    return create();
  }
}

class _FakeSession implements CameraSession {
  _FakeSession({this.initializeGate, this.stopGate});

  final Completer<void>? initializeGate;
  final Completer<void>? stopGate;
  int initializeCount = 0;
  int startCount = 0;
  int stopCount = 0;
  int disposeCount = 0;
  bool _initialized = false;
  bool _streaming = false;

  @override
  CameraController? get previewController => null;
  @override
  bool get isInitialized => _initialized;
  @override
  bool get isStreamingImages => _streaming;
  @override
  String get description => 'fake';

  @override
  Future<void> initialize() async {
    initializeCount++;
    await initializeGate?.future;
    _initialized = true;
  }

  @override
  Future<void> startImageStream(
    void Function(CameraImage image) onFrame,
  ) async {
    startCount++;
    _streaming = true;
  }

  @override
  Future<void> stopImageStream() async {
    stopCount++;
    await stopGate?.future;
    _streaming = false;
  }

  final torchCalls = <bool>[];

  @override
  Future<void> setTorch(bool on) async => torchCalls.add(on);

  @override
  Future<void> dispose() async {
    disposeCount++;
    _initialized = false;
  }
}
