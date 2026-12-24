import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/core/settings.dart';

typedef ControlledWrite = Future<File> Function(File destination, String data);

/// Only the asynchronous directory-create boundary is made deterministic.
/// The staging directory and all actual file I/O remain real.
class _ExistingDirectory implements Directory {
  _ExistingDirectory(this.actual);

  final Directory actual;

  @override
  String get path => actual.path;

  @override
  Future<Directory> create({bool recursive = false}) async => this;

  @override
  Future<Directory> createTemp([String? prefix]) => actual.createTemp(prefix);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Lets the same test drive the unmodified R12 direct-write code before the
/// authored fix. It affects only the test subclass.
class _ControlledFile implements File {
  _ControlledFile(this.actual, this.writer);

  final File actual;
  final ControlledWrite writer;

  @override
  String get path => actual.path;

  @override
  Future<File> writeAsString(
    String contents, {
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
    bool flush = false,
  }) => writer(actual, contents);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ControlledSettings extends ShellSettings {
  _ControlledSettings(Directory realDirectory)
    : super(_ExistingDirectory(realDirectory));

  final invoked = <Map<String, dynamic>>[];
  final firstEntered = Completer<void>();
  final releaseFirst = Completer<void>();
  bool blockFirst = false;
  bool failNext = false;

  File get realFile => File('${dir.path}/settings.json');

  @override
  File get file => _ControlledFile(realFile, _write);

  Future<File> _write(File destination, String data) async {
    invoked.add(jsonDecode(data) as Map<String, dynamic>);
    if (invoked.length == 1 && blockFirst) {
      firstEntered.complete();
      await releaseFirst.future;
    }
    if (failNext) {
      failNext = false;
      // Simulate failure after a partial write. Only the temporary file
      // should be affected when production uses atomic replacement.
      await destination.writeAsString('{"partial":', flush: true);
      throw FileSystemException('simulated interrupted write', destination.path);
    }
    return destination.writeAsString(data, flush: true);
  }

  // Intentionally no @override so the same test file also compiles against
  // unmodified R12, which writes its final file directly instead.
  // ignore: annotate_overrides
  Future<void> writeTemporarySettings(File temporary, String data) async {
    await _write(temporary, data);
  }
}

void main() {
  late Directory root;
  late _ControlledSettings settings;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('orion-settings-save-test-');
    settings = _ControlledSettings(root);
  });

  tearDown(() async {
    if (!settings.releaseFirst.isCompleted) settings.releaseFirst.complete();
    settings.dispose();
    await root.delete(recursive: true);
  });

  test('concurrent saves commit invocation snapshots in order', () async {
    settings.blockFirst = true;
    settings.cameraLatencyMs = 80;
    final older = settings.save();
    await settings.firstEntered.future.timeout(const Duration(seconds: 3));
    settings.cameraLatencyMs = 120;
    final newer = settings.save();
    // The controlled direct-write path has an immediate create future;
    // the production queued path must not enter the newer writer yet.
    await Future<void>.delayed(Duration.zero);
    final startedWhileOlderHeld = settings.invoked.length;
    settings.releaseFirst.complete();
    await Future.wait([older, newer]);
    expect(startedWhileOlderHeld, 1);
    expect(settings.invoked.map((j) => j['cameraLatencyMs']), [80, 120]);
    final saved = jsonDecode(await settings.realFile.readAsString()) as Map;
    expect(saved['cameraLatencyMs'], 120);
    expect(saved.keys.toSet(), settings.invoked.last.keys.toSet());
    expect(await root.list().length, 1, reason: 'temporary staging removed');
  });

  test('failed partial temporary write preserves good JSON and queue recovers', () async {
    settings.cameraLatencyMs = 80;
    await settings.save();
    final good = await settings.realFile.readAsBytes();

    settings.cameraLatencyMs = 100;
    settings.failNext = true;
    await expectLater(settings.save(), throwsA(isA<FileSystemException>()));
    final bytesAfterFailure = await settings.realFile.readAsBytes();
    final filesAfterFailure = await root.list().length;

    settings.cameraLatencyMs = 120;
    await settings.save();
    final saved = jsonDecode(await settings.realFile.readAsString()) as Map;
    expect(bytesAfterFailure, good, reason: 'interrupted save must preserve prior file');
    expect(filesAfterFailure, 1, reason: 'failed staging removed');
    expect(saved['cameraLatencyMs'], 120, reason: 'failure does not poison queue');
    expect(await root.list().length, 1, reason: 'successful staging removed');
  });
}
