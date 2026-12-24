import 'package:flutter/material.dart';

import '../core/window_manager.dart';
import 'brand.dart';

/// The shell's own window chrome, used until orion_glass registers its
/// GlassWindow through [WindowManager.chromeBuilder]. A dark frosted frame,
/// a bar beneath with the title, a close dot and a grab handle, a hover glow.
Widget plainChrome(BuildContext context, WindowState state, Widget content) {
  final focused = state.focused;
  final border = focused ? Orion.borderCyan : Orion.borderSoft;
  return Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(
        decoration: BoxDecoration(
          color: Orion.bgCard.withValues(alpha: 0.82),
          borderRadius: BorderRadius.circular(28),
          border: Border.all(color: border, width: 1.5),
          boxShadow: focused ? [BoxShadow(color: Orion.glow(0.18), blurRadius: 40, spreadRadius: 2)] : null,
        ),
        clipBehavior: Clip.antiAlias,
        child: content,
      ),
      const SizedBox(height: 10),
      Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          WindowRegion(
            kind: WindowRegionKind.close,
            child: Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Orion.bgElevated.withValues(alpha: 0.9),
                border: Border.all(color: Orion.borderSoft),
              ),
              child: const Icon(Icons.close, size: 18, color: Orion.textMuted),
            ),
          ),
          const SizedBox(width: 10),
          WindowRegion(
            kind: WindowRegionKind.bar,
            child: Container(
              height: 36,
              padding: const EdgeInsets.symmetric(horizontal: 18),
              decoration: BoxDecoration(
                color: Orion.bgElevated.withValues(alpha: 0.9),
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: border),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(width: 56, height: 5, decoration: BoxDecoration(color: Orion.textMuted, borderRadius: BorderRadius.circular(3))),
                  const SizedBox(width: 12),
                  Text(
                    state.pageTitle?.isNotEmpty == true ? state.pageTitle! : state.spec.title,
                    style: const TextStyle(fontFamily: Orion.body, fontSize: 13, color: Orion.textWhite),
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (state.loading) ...[
                    const SizedBox(width: 10),
                    const SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 1.5, color: Orion.cyan)),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(width: 10),
          WindowRegion(
            kind: WindowRegionKind.resize,
            child: Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Orion.bgElevated.withValues(alpha: 0.9),
                border: Border.all(color: Orion.borderSoft),
              ),
              child: const Icon(Icons.open_in_full, size: 16, color: Orion.textMuted),
            ),
          ),
        ],
      ),
    ],
  );
}
