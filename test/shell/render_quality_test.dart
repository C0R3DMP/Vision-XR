import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_glass/orion_glass.dart';
import 'package:orion_vision/core/apps.dart';
import 'package:orion_vision/core/viewer.dart';
import 'package:orion_vision/shell/app_specs.dart';
import 'package:orion_vision/shell/comfort.dart';
import 'package:orion_vision/shell/render_quality.dart';
import 'package:orion_vision/shell/scene.dart';

/// The pixel chain of a window on the S22 Ultra in the G05 at the default
/// fit, and the texture sizes and comfort caps chosen from it. Prints a
/// table (`QUALITY ...` lines).
void main() {
  const s22 = ScreenGeometry(sizeLogical: Size(3088 / 3.5, 1440 / 3.5), pixelRatio: 3.5, xdpi: 500);
  const dpr = 3.5;
  final eye = Size(s22.sizeLogical.width / 2, s22.sizeLogical.height);
  final scene = SceneGeometry(
    eyeSize: eye,
    viewer: ViewerProfile.g05,
    screen: s22,
    stereo: true,
    cameraAspect: 16 / 9,
    cameraHfovDeg: 72.3,
    fillPassthrough: true,
  );

  test('the chain: layer px per degree, the lens magnification, the screen px per degree', () {
    final layer = RenderQuality.layerPxPerDeg(scene, dpr);
    final screen = RenderQuality.screenPxPerDeg(scene, dpr);
    final mag = RenderQuality.lensMagnification(scene);
    // ignore: avoid_print
    print('QUALITY eye layer ${layer.toStringAsFixed(1)} px/deg, screen ${screen.toStringAsFixed(1)} px/deg at the axis, lens magnification ${mag.toStringAsFixed(2)}');
    expect(layer, closeTo(12.4, 0.3));
    expect(screen, closeTo(14.5, 0.4), reason: 'about 14.5 px per degree at the lens centre');
    expect(mag, greaterThan(1.1), reason: 'the centre of the drawing is magnified by the lens pass (the projection owns it)');
  });

  test('the old 810 px reel texture was minified past bilinear; the matched one is not', () {
    final reel = specForApp(AppCatalog.instagram);
    const d = 1.2;
    final before = RenderQuality.minification(scene, dpr, textureWidth: 810, widthM: 0.5, distanceM: d);
    final r = RenderQuality.webTexture(scene, dpr, cssSize: reel.nominalSize, widthM: reel.widthM, distanceM: d, maxWidth: reel.texturePx.width.round());
    final after = RenderQuality.minification(scene, dpr, textureWidth: r.texture.width, widthM: reel.widthM, distanceM: d);
    // ignore: avoid_print
    print('QUALITY reel ${reel.widthM} m at $d m: layer ${RenderQuality.windowLayerPx(scene, dpr, widthM: reel.widthM, distanceM: d).round()} px; '
        'texture 810 -> ${r.texture.width.round()} x ${r.texture.height.round()} at ${r.dpi} dpi; minification ${before.toStringAsFixed(2)} (0.5 m) -> ${after.toStringAsFixed(2)}');
    expect(before, greaterThan(RenderQuality.maxMinification));
    expect(after, inInclusiveRange(1.3, 1.6));
    // The CSS layout is the same: the page sees 405 x 720 CSS px.
    expect(r.texture.width * 160 / r.dpi, closeTo(reel.nominalSize.width, 4));
    expect(r.texture.height / r.texture.width, closeTo(reel.aspect, 0.01));
    // Grown 1.33 times or shrunk to 0.75 later, it stays inside 1 to 2.
    expect(RenderQuality.minification(scene, dpr, textureWidth: r.texture.width, widthM: reel.widthM * 1.33, distanceM: d), greaterThanOrEqualTo(1.0));
    expect(RenderQuality.minification(scene, dpr, textureWidth: r.texture.width, widthM: reel.widthM * 0.75, distanceM: d), lessThanOrEqualTo(2.05));
  });

  test('landscape pages and far windows', () {
    final page = specForUrl('https://example.com');
    for (final d in <double>[1.2, 2.0, 3.0]) {
      final r = RenderQuality.webTexture(scene, dpr, cssSize: page.nominalSize, widthM: page.widthM, distanceM: d, maxWidth: page.texturePx.width.round());
      final m = RenderQuality.minification(scene, dpr, textureWidth: r.texture.width, widthM: page.widthM, distanceM: d);
      // ignore: avoid_print
      print('QUALITY page ${page.widthM} m at $d m: texture ${r.texture.width.round()} x ${r.texture.height.round()} at ${r.dpi} dpi, minification ${m.toStringAsFixed(2)}');
      expect(m, lessThanOrEqualTo(RenderQuality.maxMinification + 0.01));
      expect(r.texture.width % RenderQuality.quantum, 0);
      expect(r.texture.width * 160 / r.dpi, closeTo(page.nominalSize.width, 6), reason: 'the CSS layout never changes');
      expect(r.dpi, greaterThanOrEqualTo(RenderQuality.minDpi));
    }
  });

  test('text on screen: 16 CSS px in a reel, 17 pt in the shell windows', () {
    final reel = specForApp(AppCatalog.instagram);
    final css = RenderQuality.fontScreenPx(scene, dpr, fontPx: 16, contentWidthPx: reel.nominalSize.width, widthM: reel.widthM, distanceM: 1.2);
    final notes = specForApp(AppCatalog.notes);
    final body = RenderQuality.fontScreenPx(scene, dpr, fontPx: 17, contentWidthPx: notes.nominalSize.width, widthM: notes.widthM, distanceM: 1.2);
    final bodyDeg = RenderQuality.fontDeg(fontPx: 17, contentWidthPx: notes.nominalSize.width, widthM: notes.widthM, distanceM: 1.2);
    // ignore: avoid_print
    print('QUALITY 16 CSS px in a reel: ${css.toStringAsFixed(1)} screen px; 17 pt in Notes: ${body.toStringAsFixed(1)} screen px (${bodyDeg.toStringAsFixed(2)} deg)');
    expect(css, greaterThan(13), reason: 'body text in a reel at least 13 screen px');
    expect(body, greaterThan(12));
  });

  test('comfort: no pure white at the default, the kit as it is at full brightness', () {
    final t = ComfortSettings.themeFor(brightness: ComfortSettings.defaultBrightness, legibleText: true);
    final p = t.palette;
    for (final c in <Color>[p.text, p.selected, p.barHover, p.fillPressed, p.specular]) {
      expect(c.a, lessThan(0.93), reason: 'every white is capped');
    }
    expect(p.text.a, closeTo(0.91, 0.005));
    expect(p.selected.a, closeTo(0.96 * 0.91, 0.01));
    expect(t.typography.body.fontVariations!.any((v) => v.axis == 'opsz' && v.value == 20), isTrue);
    final full = ComfortSettings.themeFor(brightness: 1, legibleText: false);
    expect(full.palette, GlassThemeData.dark().palette);
    expect(full.typography.body.fontSize, GlassThemeData.dark().typography.body.fontSize);
    expect(ComfortSettings(null).pageVeil, closeTo(0.15, 1e-9));
  });

  testWidgets('a page fades up from dark, then sits under the veil', (tester) async {
    double cover() {
      final boxes = tester.widgetList<ColoredBox>(find.byType(ColoredBox)).toList();
      return boxes.isEmpty ? 0 : boxes.first.color.a;
    }

    Widget page(bool shown) => Directionality(
          textDirection: TextDirection.ltr,
          child: SoftPage(shown: shown, veil: 0.15, child: const SizedBox(width: 100, height: 100)),
        );
    await tester.pumpWidget(page(false));
    expect(cover(), closeTo(1, 1e-6));
    await tester.pumpWidget(page(true));
    await tester.pump(const Duration(milliseconds: 100));
    final mid = cover();
    expect(mid, inExclusiveRange(0.15, 1));
    await tester.pump(const Duration(milliseconds: 500));
    expect(cover(), closeTo(0.15, 1e-3));
  });
}
