import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:isolate';

import 'fusion_record.dart';

typedef FusionRecordWriter = Future<void> Function(FusionRecord record);

/// Explicit opt-in only. At most capacity records, including the in-flight one.
/// Drop newest on saturation; never suspend perception to await disk writes.
class FeatureRecorder {
  FeatureRecorder({required FusionRecordWriter writer, this.capacity = 32})
    : _writer = writer {
    if (capacity < 1 || capacity > 1024) {
      throw ArgumentError.value(capacity, 'capacity');
    }
  }
  final FusionRecordWriter _writer;
  final int capacity;
  final Queue<FusionRecord> _queue = Queue();
  bool _enabled = false;
  bool _closed = false;
  bool _writing = false;
  Future<void>? _draining;
  String? _scenarioId;
  Object? lastError;
  int accepted = 0;
  int written = 0;
  int dropped = 0;
  int failed = 0;
  int get pending => _queue.length + (_writing ? 1 : 0);
  bool get enabled => _enabled;

  void start({required String scenarioId}) {
    if (_closed || pending != 0 || _enabled) {
      throw StateError('Recorder not idle');
    }
    if (!RegExp(r'^[a-zA-Z0-9_.:-]{1,128}$').hasMatch(scenarioId)) {
      throw ArgumentError('External pseudonymous scenario_id required');
    }
    _scenarioId = scenarioId;
    _enabled = true;
    lastError = null;
  }

  bool tryRecord(FusionRecord record) {
    if (!_enabled || _closed) return false;
    if (record.scenarioId != _scenarioId) {
      throw ArgumentError('scenario_id mismatch');
    }
    if (pending >= capacity) {
      dropped++;
      return false;
    }
    _queue.add(record);
    accepted++;
    _draining ??= Future<void>(_drain).whenComplete(() => _draining = null);
    return true;
  }

  Future<void> _drain() async {
    while (_queue.isNotEmpty) {
      final record = _queue.removeFirst();
      _writing = true;
      try {
        await _writer(record);
        written++;
      } catch (error) {
        lastError = error;
        failed++;
        _enabled = false;
        dropped += _queue.length;
        _queue.clear();
      } finally {
        _writing = false;
      }
    }
  }

  Future<void> stop() async {
    _enabled = false;
    await _draining;
  }

  Future<void> close() async {
    _closed = true;
    await stop();
  }
}

/// JSON encoding and actual file I/O run outside the UI isolate. The recorder
/// allows only one in-flight write, so the worker never acquires an unbounded
/// mailbox. Opening a new file is explicit and refuses to overwrite anything.
class FusionJsonlFileWriter {
  FusionJsonlFileWriter._(this._isolate, this._port, this._acks);
  final Isolate _isolate;
  final SendPort _port;
  final ReceivePort _acks;
  Completer<void>? _pending;
  bool _closed = false;

  static Future<FusionJsonlFileWriter> open(String path) async {
    final acks = ReceivePort();
    final ready = Completer<SendPort>();
    FusionJsonlFileWriter? writer;
    acks.listen((dynamic message) {
      if (message is SendPort) {
        ready.complete(message);
        return;
      }
      if (writer == null) {
        if (!ready.isCompleted) {
          ready.completeError(
            const FileSystemException('JSONL worker startup failed'),
          );
        }
        return;
      }
      final pending = writer._pending;
      writer._pending = null;
      if (message == true) {
        pending?.complete();
      } else {
        pending?.completeError(FileSystemException('JSONL write failed'));
      }
    });
    final isolate = await Isolate.spawn(
      _fileWorker,
      [path, acks.sendPort],
      onError: acks.sendPort,
      onExit: acks.sendPort,
    );
    try {
      final port = await ready.future.timeout(const Duration(seconds: 10));
      writer = FusionJsonlFileWriter._(isolate, port, acks);
      return writer;
    } catch (_) {
      isolate.kill(priority: Isolate.immediate);
      acks.close();
      rethrow;
    }
  }

  Future<void> write(FusionRecord record) {
    if (_closed || _pending != null) throw StateError('Writer closed or busy');
    final pending = Completer<void>();
    _pending = pending;
    _port.send(record);
    return pending.future.timeout(
      const Duration(seconds: 15),
      onTimeout: () {
        _closed = true;
        _pending = null;
        _isolate.kill(priority: Isolate.immediate);
        _acks.close();
        throw TimeoutException('JSONL acknowledgement timeout');
      },
    );
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _pending?.future;
    final pending = Completer<void>();
    _pending = pending;
    _port.send(null);
    try {
      await pending.future.timeout(const Duration(seconds: 15));
    } finally {
      _acks.close();
      _isolate.kill();
    }
  }
}

Future<void> _fileWorker(List<Object> arguments) async {
  final path = arguments[0] as String;
  final reply = arguments[1] as SendPort;
  final commands = ReceivePort();
  RandomAccessFile file;
  try {
    // Exclusive creation; an existing capture must never be truncated.
    await File(path).create(exclusive: true);
    file = await File(path).open(mode: FileMode.writeOnlyAppend);
  } catch (_) {
    reply.send(false);
    commands.close();
    return;
  }
  reply.send(commands.sendPort);
  await for (final command in commands) {
    if (command == null) {
      try {
        await file.flush();
        await file.close();
        reply.send(true);
      } catch (_) {
        reply.send(false);
      }
      commands.close();
      break;
    }
    try {
      await file.writeString((command as FusionRecord).toJsonLine());
      await file.flush();
      reply.send(true);
    } catch (_) {
      reply.send(false);
    }
  }
}
