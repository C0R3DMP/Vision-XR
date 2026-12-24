import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:orion_glass/orion_glass.dart' show registerGlassLicenses;

import 'app/app.dart';
import 'app/di.dart';
import 'app/quiet_errors.dart';
import 'shell/brand.dart';
import 'shell/mouse_input.dart';

void main() {
  // Everything runs in one guarded zone. Nothing is logged or sent anywhere;
  // an error nothing caught is named by its type only (quiet_errors.dart).
  runZonedGuarded(
    () async {
      OrionBinding();
      installQuietErrorHandlers();
      registerGlassLicenses();
      await SystemChrome.setPreferredOrientations([DeviceOrientation.landscapeLeft]);
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      runApp(const _Boot());
    },
    (error, stack) => reportUncaught('zone', error),
  );
}

/// Draws the brand at once, then builds the runtime; a failure is shown on
/// screen and in the log instead of a frozen splash.
class _Boot extends StatefulWidget {
  const _Boot();

  @override
  State<_Boot> createState() => _BootState();
}

class _BootState extends State<_Boot> {
  OrionRuntime? _runtime;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_start());
  }

  Future<void> _start() async {
    try {
      final r = await OrionRuntime.create().timeout(const Duration(seconds: 20));
      if (mounted) setState(() => _runtime = r);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final r = _runtime;
    if (r != null) return OrionVisionApp(runtime: r);
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: Orion.theme(),
      home: Scaffold(
        backgroundColor: Orion.bg,
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const OrionStar(size: 72),
              const SizedBox(height: 12),
              const Text('Orion', style: TextStyle(fontFamily: Orion.display, fontSize: 40, color: Orion.textWhite)),
              const SizedBox(height: 6),
              const Text('VISION', style: TextStyle(fontFamily: Orion.mono, fontSize: 12, letterSpacing: 5, color: Orion.cyanSoft)),
              const SizedBox(height: 24),
              if (_error == null)
                const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 1.5, color: Orion.cyan))
              else
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 40),
                  child: Text('start failed: $_error', style: const TextStyle(fontFamily: Orion.mono, fontSize: 11, color: Orion.textMuted)),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
