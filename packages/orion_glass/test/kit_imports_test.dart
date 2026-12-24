import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final files = Directory('lib')
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.dart'))
      .toList();

  test('no Material or Cupertino widgets in the kit', () {
    for (final f in files) {
      final src = f.readAsStringSync();
      expect(src.contains('package:flutter/material.dart'), isFalse, reason: f.path);
      expect(src.contains('package:flutter/cupertino.dart'), isFalse, reason: f.path);
    }
  });
}
