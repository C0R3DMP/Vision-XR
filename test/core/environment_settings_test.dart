import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/core/settings.dart';

void main() {
  late Directory dir;
  late ShellSettings settings;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('orion-environment-');
    settings = ShellSettings(dir);
  });

  tearDown(() async {
    settings.dispose();
    await dir.delete(recursive: true);
  });

  test('new installs and R13 files without a valid environment start in Home', () async {
    await settings.load();
    expect(settings.environmentMode, 'home');
    for (final old in [{}, {'environmentMode': 4}, {'environmentMode': 'wrong'}]) {
      await settings.file.writeAsString(jsonEncode(old));
      await settings.load();
      expect(settings.environmentMode, 'home');
      expect(settings.cameraVisible, isFalse);
    }
  });

  test('environment selection notifies immediately and persists normally', () async {
    await settings.selectEnvironment('camera');
    final notified = <String>[];
    settings.addListener(() => notified.add(settings.environmentMode));
    final pending = settings.selectEnvironment('home');
    expect(settings.cameraVisible, isFalse);
    expect(notified, ['home']);
    await pending;
    await settings.selectEnvironment('beach');
    final reloaded = ShellSettings(dir);
    addTearDown(reloaded.dispose);
    await reloaded.load();
    expect(reloaded.environmentMode, 'beach');
    expect(reloaded.cameraVisible, isFalse);
    await reloaded.selectEnvironment('invalid');
    expect(reloaded.environmentMode, 'beach');
    await reloaded.selectEnvironment('camera');
    await settings.load();
    expect(settings.environmentMode, 'camera');
    expect(settings.cameraVisible, isTrue);
  });

  test('rapid environment switches commit the newest choice', () async {
    await Future.wait([
      settings.selectEnvironment('beach'),
      settings.selectEnvironment('home'),
      settings.selectEnvironment('camera'),
    ]);
    await settings.load();
    expect(settings.environmentMode, 'camera');
  });
}
