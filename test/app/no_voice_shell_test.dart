import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/shell/settings_panel.dart';

void main() {
  test('voice and model settings are absent while ordinary pages remain', () {
    final labels = SettingsPanel.sections.map((page) => page.$1);
    expect(labels, containsAll(['Display', 'Hands', 'Apps', 'About']));
    expect(labels, isNot(contains('Assistant')));
    expect(labels, isNot(contains('Voice')));
  });

  test('normal app entrance and production source do not bind voice services', () {
    final launcher = File('lib/app/app.dart').readAsStringSync();
    expect(launcher, contains('ShellScreen(runtime: runtime)'));
    expect(launcher, isNot(contains('SetupGate')));
    for (final file in Directory('lib').listSync(recursive: true).whereType<File>()) {
      if (!file.path.endsWith('.dart')) continue;
      final code = file.readAsStringSync();
      expect(code, isNot(contains('package:orion_assistant/')), reason: file.path);
      expect(code, isNot(contains('orion/speech')), reason: file.path);
      expect(code, isNot(contains('orion/wake')), reason: file.path);
    }
  });
}
