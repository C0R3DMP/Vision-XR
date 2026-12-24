import 'package:flutter/material.dart';

import 'brand.dart';

/// Head-locked status in the corner of each eye: frame rate, hands rate,
/// head pose, wake word and assistant state. Small, mono, cyan.
class HudPanel extends StatelessWidget {
  const HudPanel({super.key, required this.lines, this.listening = false, this.compact = false});
  final List<String> lines;
  final bool listening;

  /// Smaller text and padding, for the short form.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: Orion.bg.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: listening ? Orion.borderCyan : Orion.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const OrionStar(size: 14, glow: false),
              const SizedBox(width: 5),
              const Text('ORION', style: TextStyle(fontFamily: Orion.mono, fontSize: 9, letterSpacing: 2.5, color: Orion.cyanSoft)),
              if (listening) ...[
                const SizedBox(width: 8),
                Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(shape: BoxShape.circle, color: Orion.cyan, boxShadow: [BoxShadow(color: Orion.glow(0.8), blurRadius: 8)]),
                ),
              ],
            ],
          ),
          for (final l in lines)
            Text(
              l,
              // The thermal warning stands out (amber, brighter).
              style: TextStyle(fontFamily: Orion.mono, fontSize: (l.startsWith('HOT') ? 9.5 : 8.5) - (compact ? 1.5 : 0), color: l.startsWith('HOT') ? const Color(0xfff5b041) : Orion.textMuted, height: 1.35),
            ),
        ],
      ),
    );
  }
}
