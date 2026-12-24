import 'package:flutter/material.dart';

import '../shell/brand.dart';
import '../shell/shell_screen.dart';
import 'di.dart';

class OrionVisionApp extends StatelessWidget {
  const OrionVisionApp({super.key, required this.runtime});
  final OrionRuntime runtime;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Orion Vision',
      debugShowCheckedModeBanner: false,
      theme: Orion.theme(),
      home: ShellScreen(runtime: runtime),
    );
  }
}
