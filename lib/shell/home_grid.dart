import 'package:flutter/material.dart';

import '../core/apps.dart';
import '../core/window_manager.dart';
import 'brand.dart';
import 'app_specs.dart';

/// The shell's own home view: round app icons that open windows. Replaced by
/// orion_glass's HomeView when it registers.
class HomeGrid extends StatelessWidget {
  const HomeGrid({super.key});

  static IconData iconFor(String name) => switch (name) {
        'instagram' => Icons.camera_alt_outlined,
        'youtube' => Icons.play_circle_outline,
        'x' => Icons.alternate_email,
        'docs' => Icons.description_outlined,
        'notes' => Icons.sticky_note_2_outlined,
        'safari' => Icons.public,
        'tv' => Icons.tv,
        _ => Icons.apps,
      };

  static Future<void> openApp(BuildContext context, AppEntry app) =>
      WindowScope.of(context).open(specForApp(app, native: OrionScope.of(context).input.nativeApps));

  @override
  Widget build(BuildContext context) {
    return Container(
      color: Orion.bg.withValues(alpha: 0.7),
      padding: const EdgeInsets.all(28),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: const [
              OrionStar(size: 34),
              SizedBox(width: 10),
              Text('Orion', style: TextStyle(fontFamily: Orion.display, fontSize: 30, color: Orion.textWhite)),
            ],
          ),
          const SizedBox(height: 6),
          const Text('VISION', style: TextStyle(fontFamily: Orion.mono, fontSize: 11, letterSpacing: 4, color: Orion.cyanSoft)),
          const SizedBox(height: 26),
          Wrap(
            spacing: 22,
            runSpacing: 22,
            alignment: WrapAlignment.center,
            children: [
              for (final app in AppCatalog.all)
                WindowRegion(
                  kind: WindowRegionKind.control,
                  tag: app.id,
                  child: _AppIcon(app: app, onTap: () => openApp(context, app)),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _AppIcon extends StatefulWidget {
  const _AppIcon({required this.app, required this.onTap});
  final AppEntry app;
  final VoidCallback onTap;

  @override
  State<_AppIcon> createState() => _AppIconState();
}

class _AppIconState extends State<_AppIcon> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedScale(
          scale: _hover ? 1.12 : 1,
          duration: const Duration(milliseconds: 180),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 84,
                height: 84,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Orion.bgElevated,
                  border: Border.all(color: _hover ? Orion.borderCyan : Orion.borderSoft),
                  boxShadow: _hover ? [BoxShadow(color: Orion.glow(0.25), blurRadius: 24)] : null,
                ),
                child: Icon(HomeGrid.iconFor(widget.app.icon), size: 36, color: _hover ? Orion.cyan : Orion.textWhite),
              ),
              const SizedBox(height: 8),
              Text(widget.app.title, style: const TextStyle(fontFamily: Orion.body, fontSize: 13, color: Orion.textWhite)),
            ],
          ),
        ),
      ),
    );
  }
}
