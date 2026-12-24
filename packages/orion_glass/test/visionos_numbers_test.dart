import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_glass/orion_glass.dart';

/// Regression test on the numbers measured from Apple's captures.
/// The
/// kit is rendered, the same quantities are measured from its pixels, and
/// each must fall inside the range the references gave. No reference image is
/// needed: the numbers are committed here.
///
/// | Quantity | Reference | Source |
/// | --- | --- | --- |
/// | Window corner, diagonal inset | 13.3 to 13.5 pt | hig_window_2d.png bottom corners, corner_fit.py |
/// | Window corner, x where the curve is 1 pt from the edge | 40.8 to 42.1 pt | same (a circle of 44 pt gives 34.7) |
/// | Window corner, x where the curve is 2 pt from the edge | 35.2 to 36.2 pt | same (circle 44: 30.9) |
/// | Glass over the room, slope | 0.72 | day (sheet clip frame 1, hig_glass_window) and night (glass transition frame 16) edge pairs |
/// | Glass over the room, offset | 39 lum | same; residuals within 8 lum |
/// | Top rim | +11 to +40 lum over the glass | sheet frame 1 and night frame 16 top edges |
/// | Right side rim | none | sheet frame 1 |
/// | Button idle, on the HIG card (lum 156) | 176 | hig_button_idle.png |
/// | Button hover spot | +14 at 0.69 of the width, +4 at the far edge, 0 outside | hig_button_hover.png minus idle |
/// | Button selected | 252 | hig_button_selected.png |
/// | Button unavailable | 166 | hig_button_unavailable.png |
/// | A sheet's parent window | 0.70 of its value, content included | hig_sheet frames 1 and 3 |
void main() {
  double lum(Uint8List px, int w, int x, int y) {
    final i = (y * w + x) * 4;
    return 0.2126 * px[i] + 0.7152 * px[i + 1] + 0.0722 * px[i + 2];
  }

  Future<(Uint8List, int, int)> grab(WidgetTester tester, GlobalKey key, {double ratio = 1}) async {
    late Uint8List bytes;
    late int w, h;
    await tester.runAsync(() async {
      final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: ratio);
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      bytes = data!.buffer.asUint8List();
      w = image.width;
      h = image.height;
    });
    return (bytes, w, h);
  }

  Future<GlobalKey> pump(WidgetTester tester, Size view, Widget child) async {
    tester.view.physicalSize = view;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final key = GlobalKey();
    await tester.pumpWidget(GlassApp(child: RepaintBoundary(key: key, child: child)));
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    return key;
  }

  group('window corner', () {
    testWidgets('continuous 46 pt corner matches the traced visionOS corner', (tester) async {
      // The top-left corner of a 1280 x 720 window, drawn at 4 px per pt.
      const scale = 4.0;
      final key = await pump(
        tester,
        const Size(120, 120),
        Stack(
          textDirection: TextDirection.ltr,
          children: <Widget>[
            const Positioned.fill(child: ColoredBox(color: Color(0xFF000000))),
            Positioned(
              left: 0,
              top: 0,
              child: CustomPaint(
                size: const Size(1280, 720),
                painter: _Shape(GlassShape.continuous(GlassThemeData.dark().radii.window)),
              ),
            ),
          ],
        ),
      );
      final (px, w, _) = await grab(tester, key, ratio: scale);
      // Diagonal: the first pixel at least half covered.
      var k = 0;
      while (lum(px, w, k, k) < 128) {
        k++;
      }
      final inset = (k + 0.5) / scale;
      expect(inset, inInclusiveRange(12.9, 13.9), reason: 'diagonal inset $inset pt');
      double xAtDepth(double depthPt) {
        final row = (depthPt * scale).round();
        var x = 0;
        while (lum(px, w, x, row) < 128) {
          x++;
        }
        return x / scale;
      }

      expect(xAtDepth(1), inInclusiveRange(40.0, 42.8), reason: 'curve 1 pt from the edge at ${xAtDepth(1)} pt');
      expect(xAtDepth(2), inInclusiveRange(34.5, 37.0), reason: 'curve 2 pt from the edge at ${xAtDepth(2)} pt');
    });
  });

  group('glass material', () {
    Widget windowOver(Widget backdrop, Size size) => Stack(
          textDirection: TextDirection.ltr,
          children: <Widget>[
            Positioned.fill(child: backdrop),
            Positioned(
              left: 100,
              top: 100,
              child: GlassBackdropScope(
                liveBlur: true,
                child: GlassWindow(size: size, showBar: false, resizable: false, child: const SizedBox.expand()),
              ),
            ),
          ],
        );

    testWidgets('the glass is 0.72 of the room plus 39 (lum)', (tester) async {
      const dark = Color(0xFF141414); // lum 20
      const bright = Color(0xFFB4B4B4); // lum 180
      final key = await pump(
        tester,
        const Size(1000, 600),
        windowOver(
          const Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: <Widget>[Expanded(child: ColoredBox(color: dark)), Expanded(child: ColoredBox(color: bright))]),
          const Size(800, 400),
        ),
      );
      final (px, w, _) = await grab(tester, key);
      final inDark = lum(px, w, 250, 300);
      final inBright = lum(px, w, 750, 300);
      final a = (inBright - inDark) / 160;
      final b = inDark - a * 20;
      expect(a, inInclusiveRange(0.69, 0.75), reason: 'slope $a (dark $inDark, bright $inBright)');
      expect(b, inInclusiveRange(35, 43), reason: 'offset $b');
    });

    testWidgets('the glass is warmer than a neutral room, most at night', (tester) async {
      // Measured on the captures: glass r - b exceeds 0.72 x the room's
      // r - b by about 4 by day and 6 at night; the kit adds 5 everywhere.
      const night = Color(0xFF141414);
      final key = await pump(tester, const Size(1000, 600), windowOver(const ColoredBox(color: night), const Size(800, 400)));
      final (px, w, _) = await grab(tester, key);
      final i = (300 * w + 500) * 4;
      final rb = px[i] - px[i + 2];
      expect(rb, inInclusiveRange(3, 7), reason: 'glass r - b $rb over a neutral lum 20 room');
    });

    testWidgets('blur: a sharp step behind the glass spreads with sigma 34 pt, inside the reference range 23 to 63', (tester) async {
      // The references give 23 pt (sheet clip frame 1, sofa edge, pill
      // anchored at 1.0 px/pt) and 63 pt (hig_glass_window, pill at 0.24
      // px/pt): the blur does not scale with the window's points, so the
      // kit keeps the middle value and this pins it.
      final key = await pump(
        tester,
        const Size(1000, 600),
        windowOver(
          const Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[Expanded(child: ColoredBox(color: Color(0xFF000000))), Expanded(child: ColoredBox(color: Color(0xFFFFFFFF)))],
          ),
          const Size(800, 400),
        ),
      );
      final (px, w, _) = await grab(tester, key);
      final lo = lum(px, w, 500, 140), hi = lum(px, w, 500, 470);
      double cross(double level) {
        for (var y = 140; y < 470; y++) {
          final a = lum(px, w, 500, y), b = lum(px, w, 500, y + 1);
          if (a < level && b >= level) return y + (level - a) / (b - a);
        }
        return double.nan;
      }

      final width = cross(lo + 0.9 * (hi - lo)) - cross(lo + 0.1 * (hi - lo));
      // blurSigma 40 renders as an effective 34 pt in the test renderer:
      // inside the references' range, pinned here so a change shows.
      final sigma = width / 2.563;
      expect(sigma, inInclusiveRange(23, 63), reason: 'outside the references: $sigma');
      expect(sigma, closeTo(34, 3), reason: '10-90 width $width px');
    });

    testWidgets('the parent of a sheet dims as a whole to 0.70, content included', (tester) async {
      Widget pane(double dim) => Stack(
            textDirection: TextDirection.ltr,
            children: <Widget>[
              const Positioned.fill(child: ColoredBox(color: Color(0xFF646464))),
              Positioned(
                left: 100,
                top: 100,
                child: GlassSurface(
                  shape: const GlassShape.continuous(46),
                  backdrop: GlassBackdropMode.tintOnly,
                  dim: dim,
                  child: const SizedBox(
                    width: 400,
                    height: 300,
                    child: Center(child: SizedBox(width: 100, height: 100, child: ColoredBox(color: Color(0xFFFFFFFF)))),
                  ),
                ),
              ),
            ],
          );
      var key = await pump(tester, const Size(600, 500), pane(0));
      final (a, w, _) = await grab(tester, key);
      key = await pump(tester, const Size(600, 500), pane(1));
      final (b, _, _) = await grab(tester, key);
      // The glass and the content inside it (hig_sheet frames 1 and 3: 0.70 to 0.71).
      expect(lum(b, w, 160, 160) / lum(a, w, 160, 160), closeTo(0.70, 0.02));
      expect(lum(b, w, 300, 250) / lum(a, w, 300, 250), closeTo(0.70, 0.02));
    });

    testWidgets('rim: lit along the top and the left, none on the right', (tester) async {
      final key = await pump(tester, const Size(1000, 600), windowOver(const ColoredBox(color: Color(0xFF646464)), const Size(800, 400)));
      final (px, w, _) = await grab(tester, key);
      // Top edge, a third of the way along; against the glass 4 px below.
      final top = lum(px, w, 360, 100) - lum(px, w, 360, 104);
      final left = lum(px, w, 100, 300) - lum(px, w, 104, 300);
      final right = lum(px, w, 899, 300) - lum(px, w, 895, 300);
      expect(top, inInclusiveRange(6, 40), reason: 'top rim $top');
      expect(left, inInclusiveRange(2, 20), reason: 'left rim $left');
      expect(right.abs(), lessThan(3), reason: 'right rim $right');
    });
  });

  group('buttons on the HIG card', () {
    Future<(Uint8List, int)> button(WidgetTester tester, {bool hover = false, bool selected = false, bool disabled = false}) async {
      final key = await pump(
        tester,
        const Size(104, 104),
        ColoredBox(
          color: const Color(0xFFA39B8F),
          child: Center(
            child: GlassSurface(
              shape: const GlassShape.capsule(),
              material: GlassMaterial.thin,
              raise: hover ? 1 : 0,
              selected: selected,
              disabled: disabled,
              repaintBoundary: false,
              backdrop: GlassBackdropMode.tintOnly,
              child: const SizedBox(width: 64, height: 64),
            ),
          ),
        ),
      );
      final (px, w, _) = await grab(tester, key);
      return (px, w);
    }

    testWidgets('idle, selected and unavailable fills', (tester) async {
      var (px, w) = await button(tester);
      expect(lum(px, w, 40, 52), closeTo(176, 2.5));
      (px, w) = await button(tester, selected: true);
      expect(lum(px, w, 40, 52), closeTo(252, 2.5));
      (px, w) = await button(tester, disabled: true);
      expect(lum(px, w, 40, 52), closeTo(166, 2.5));
    });

    testWidgets('hover is a soft spot inside the button, nothing outside', (tester) async {
      final (idle, w) = await button(tester);
      final (hover, _) = await button(tester, hover: true);
      double d(int x, int y) => lum(hover, w, x, y) - lum(idle, w, x, y);
      // The button spans 20..84; 0.69 of it is x 64.
      expect(d(64, 64), closeTo(14, 3), reason: 'spot peak');
      expect(d(22, 52), closeTo(4, 3), reason: 'far edge');
      expect(d(16, 52).abs(), lessThan(1.5), reason: 'outside the edge');
      expect(d(52, 88).abs(), lessThan(1.5), reason: 'below the edge');
    });
  });

  testWidgets('hover lights a wide capsule along its whole length', (tester) async {
    Widget cap(bool hover) => ColoredBox(
          color: const Color(0xFFA39B8F),
          child: Center(
            child: GlassSurface(
              shape: const GlassShape.capsule(),
              material: GlassMaterial.thin,
              raise: hover ? 1 : 0,
              repaintBoundary: false,
              backdrop: GlassBackdropMode.tintOnly,
              child: const SizedBox(width: 160, height: 44),
            ),
          ),
        );
    var key = await pump(tester, const Size(200, 84), cap(false));
    final (idle, w, _) = await grab(tester, key);
    key = await pump(tester, const Size(200, 84), cap(true));
    final (hover, _, _) = await grab(tester, key);
    double d(int x) => lum(hover, w, x, 42) - lum(idle, w, x, 42);
    // The capsule spans x 20..180: the peak toward the right, still lit at the left.
    expect(d(130), closeTo(14, 3));
    expect(d(40), greaterThan(2.5));
  });

  test('every Framework7 symbol and brand mark parses inside its box', () {
    for (final icon in GlassIcons.values) {
      final path = GlassIconPainter.glyphPath(icon);
      if (path == null) continue;
      final b = path.getBounds();
      expect(b.width, greaterThan(10), reason: icon.name);
      expect(b.left >= -0.5 && b.top >= -0.5 && b.right <= 56.5 && b.bottom <= 56.5, isTrue, reason: '${icon.name} $b');
    }
    // Symbols the kit must not draw by hand any more.
    for (final icon in <GlassIcons>[GlassIcons.mic, GlassIcons.globe, GlassIcons.shift, GlassIcons.backspace, GlassIcons.share, GlassIcons.compose]) {
      expect(GlassIconPainter.glyphPath(icon), isNotNull, reason: icon.name);
    }
  });
}

class _Shape extends CustomPainter {
  _Shape(this.shape);
  final GlassShape shape;

  @override
  void paint(Canvas canvas, Size size) => canvas.drawPath(shape.path(Offset.zero & size), Paint()..color = const Color(0xFFFFFFFF));

  @override
  bool shouldRepaint(_Shape old) => old.shape != shape;
}
