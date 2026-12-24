import 'dart:math' as math;

import 'package:flutter/widgets.dart';

/// A test window for hand accuracy: a 3 x 3 grid of round targets over the
/// whole window. Every touch released on the window is measured against the
/// nearest target's centre (window px, in memory), so the offsets show where pinches
/// land across the view. Opened with `hands:grid`; the numbers come out of
/// `hands:stats`.
class HandGridPanel extends StatefulWidget {
  const HandGridPanel({super.key});

  static const Size nominal = Size(450, 350);
  static const double targetRadius = 22;

  /// Every release: the target index, the offset from its centre in window
  /// px, and whether it fell inside the target.
  static final List<({int target, Offset offset, bool hit})> log = [];

  static List<Offset> centres(Size size) => [
        for (var r = 0; r < 3; r++)
          for (var c = 0; c < 3; c++) Offset(size.width * (0.15 + 0.35 * c), size.height * (0.15 + 0.35 * r)),
      ];

  /// The median and 95th percentile offset in window px, and the hit share.
  static ({int n, double medianPx, double p95Px, double hitShare}) summary() {
    if (log.isEmpty) return (n: 0, medianPx: 0, p95Px: 0, hitShare: 0);
    final d = [for (final e in log) e.offset.distance]..sort();
    return (
      n: d.length,
      medianPx: d[(d.length - 1) ~/ 2],
      p95Px: d[((d.length - 1) * 0.95).round()],
      hitShare: log.where((e) => e.hit).length / log.length,
    );
  }

  @override
  State<HandGridPanel> createState() => _HandGridPanelState();
}

class _HandGridPanelState extends State<HandGridPanel> {
  int? _lastTarget;

  void _up(Offset local, Size size) {
    final cs = HandGridPanel.centres(size);
    var best = 0;
    for (var i = 1; i < cs.length; i++) {
      if ((cs[i] - local).distance < (cs[best] - local).distance) best = i;
    }
    final off = local - cs[best];
    HandGridPanel.log.add((target: best, offset: off, hit: off.distance <= HandGridPanel.targetRadius));
    setState(() => _lastTarget = best);
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, box) {
          final size = Size(box.maxWidth, box.maxHeight);
          final cs = HandGridPanel.centres(size);
          return Listener(
            behavior: HitTestBehavior.opaque,
            onPointerUp: (e) => _up(e.localPosition, size),
            child: Stack(
              children: [
                const Positioned.fill(child: ColoredBox(color: Color(0x33000000))),
                for (var i = 0; i < cs.length; i++)
                  Positioned(
                    left: cs[i].dx - HandGridPanel.targetRadius,
                    top: cs[i].dy - HandGridPanel.targetRadius,
                    width: HandGridPanel.targetRadius * 2,
                    height: HandGridPanel.targetRadius * 2,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: Color(i == _lastTarget ? 0xCCFFFFFF : 0x66FFFFFF),
                        border: Border.all(color: const Color(0xFFFFFFFF), width: 1.5),
                      ),
                    ),
                  ),
                Positioned(
                  left: 8,
                  bottom: 6,
                  child: Text(
                    _label(),
                    style: const TextStyle(fontSize: 12, color: Color(0xFFFFFFFF)),
                  ),
                ),
              ],
            ),
          );
        },
      );

  String _label() {
    final s = HandGridPanel.summary();
    if (s.n == 0) return 'pinch each circle';
    return '${s.n} taps, ${(s.hitShare * 100).round()}% inside, median ${s.medianPx.toStringAsFixed(1)} px';
  }
}

/// Window px of a window of [widthM] whose nominal width is [nominalWidth],
/// at [distanceM], to degrees.
double windowPxToDeg(double px, {required double widthM, required double nominalWidth, required double distanceM}) =>
    math.atan(px * widthM / nominalWidth / distanceM) * 180 / math.pi;
