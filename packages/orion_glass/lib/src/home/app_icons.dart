import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import '../brand/glass_icons.dart';
import 'brand_glyph_data.dart';

/// The apps on the Home View, in the order the honeycomb shows them. The order copies the
/// reference's colour composition: a dark, a white, a teal and a grey tile
/// on top; a gradient, a blue, a white, a red and a blue tile across the
/// middle; blue, green, yellow and a glass tile at the bottom.
enum OrionApp {
  x,
  music,
  orion,
  settings,
  instagram,
  browser,
  photos,
  youtube,
  docs,
  files,
  keyboard,
  notes,
  environments,
}

extension OrionAppInfo on OrionApp {
  String get label => switch (this) {
        OrionApp.instagram => 'Instagram',
        OrionApp.youtube => 'YouTube',
        OrionApp.x => 'X',
        OrionApp.docs => 'Docs',
        OrionApp.notes => 'Notes',
        OrionApp.orion => 'Orion',
        OrionApp.settings => 'Settings',
        OrionApp.browser => 'Browser',
        OrionApp.photos => 'Photos',
        OrionApp.music => 'Music',
        OrionApp.files => 'Files',
        OrionApp.keyboard => 'Keyboard',
        OrionApp.environments => 'Environments',
      };

  /// Launch URL for the web apps, null for the shell's own windows.
  String? get url => switch (this) {
        OrionApp.instagram => 'https://www.instagram.com/reels/',
        OrionApp.youtube => 'https://m.youtube.com/',
        OrionApp.x => 'https://x.com/home',
        OrionApp.docs => 'https://docs.google.com/',
        OrionApp.browser => 'https://www.google.com/',
        OrionApp.music => 'https://music.youtube.com/',
        _ => null,
      };
}

/// Paints a round app icon the way the visionOS Home View shows them
/// (guide_apps_view.png, enlarged 8x): a flat disc with a gentle light from
/// the top, a foreground glyph a little short of opaque that stands a hair
/// off the disc, no drop shadow and no dark edge at rest (the wall beside
/// the Music icon reads the same lum 150 to 160 right up to the disc). On
/// hover the layers separate: the glyph lifts and grows 4% and a soft shadow
/// appears under the disc.
///
/// Brand marks come from Simple Icons (CC0, brand_glyph_data.dart); the
/// system glyphs from Framework7 Icons (MIT); the Notes page and the Orion
/// star are drawn for the kit. No Apple artwork.
class AppIconPainter extends CustomPainter {
  AppIconPainter(this.app, {this.raise = 0});

  final OrionApp app;
  final double raise;

  static final Map<String, Path> _brand = <String, Path>{};

  static Path? _brandPath(OrionApp app) {
    final d = brandPathData[app.name];
    if (d == null) return null;
    return _brand.putIfAbsent(app.name, () => GlassIconPainter.parseSvgPath(d));
  }

  /// The disc's colours: (face top, face bottom).
  static (Color, Color) face(OrionApp app) => switch (app) {
        OrionApp.instagram => (const Color(0xFFD62F9F), const Color(0xFFF8A13B)),
        OrionApp.youtube => (const Color(0xFFFF3B52), const Color(0xFFE10E2B)),
        OrionApp.x => (const Color(0xFF2B2B2F), const Color(0xFF0E0E10)),
        OrionApp.docs => (const Color(0xFF5B9BF8), const Color(0xFF2F72E3)),
        OrionApp.notes => (const Color(0xFFFBE07A), const Color(0xFFF1CC4E)),
        OrionApp.orion => (const Color(0xFF3FA6A8), const Color(0xFF1C6E79)),
        OrionApp.settings => (const Color(0xFFA9B4C9), const Color(0xFF7F8AA2)),
        OrionApp.browser => (const Color(0xFF4FA8FF), const Color(0xFF1E6FE8)),
        OrionApp.photos => (const Color(0xFFFFFFFF), const Color(0xFFE9E9EC)),
        OrionApp.music => (const Color(0xFFFFFFFF), const Color(0xFFEDEDF0)),
        OrionApp.files => (const Color(0xFF4C9BFF), const Color(0xFF2774EA)),
        OrionApp.keyboard => (const Color(0xFF6BDB6F), const Color(0xFF34B848)),
        OrionApp.environments => (const Color(0x80A6A6AE), const Color(0x8070707A)),
      };

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final c = rect.center;
    final r = size.shortestSide / 2;

    if (raise > 0) {
      // Hover only: the disc lifts off the room and casts a soft shadow.
      canvas.drawCircle(
        c + Offset(0, r * 0.12 * raise),
        r * 0.94,
        Paint()
          ..color = Color.fromRGBO(0, 0, 0, 0.25 * raise)
          ..maskFilter = ui.MaskFilter.blur(ui.BlurStyle.normal, r * 0.18),
      );
    }

    final (top, bottom) = face(app);
    final faceRect = Rect.fromCircle(center: c, radius: r);
    if (app == OrionApp.instagram) {
      canvas.drawCircle(
        c,
        r,
        Paint()
          ..shader = ui.Gradient.linear(faceRect.bottomLeft, faceRect.topRight, const <Color>[
            Color(0xFFFBD446),
            Color(0xFFF2306E),
            Color(0xFF8A2BD8),
          ], const <double>[0, 0.52, 1]),
      );
    } else {
      canvas.drawCircle(c, r, Paint()..shader = ui.Gradient.linear(faceRect.topCenter, faceRect.bottomCenter, <Color>[top, bottom]));
    }
    // A soft light from the top of the face, as the captured discs show.
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..shader = ui.Gradient.linear(faceRect.topCenter, faceRect.bottomCenter, const <Color>[
          Color(0x1FFFFFFF),
          Color(0x00FFFFFF),
          Color(0x00000000),
          Color(0x0F000000),
        ], const <double>[0, 0.5, 0.6, 1]),
    );

    if (app == OrionApp.orion) {
      // Orion's own tile: a faint glow behind the star.
      canvas.drawCircle(
        c,
        r * 0.8,
        Paint()
          ..shader = ui.Gradient.radial(c, r * 0.8, <Color>[
            const Color(0xFFD8F6F4).withValues(alpha: 0.35 + 0.25 * raise),
            const Color(0x00D8F6F4),
          ]),
      );
    }

    // The foreground layer, its faint shadow on the disc, then the glyph.
    final lift = r * (0.025 + 0.05 * raise);
    final scale = 1 + 0.04 * raise;
    final layers = _foreground(c, r);
    canvas.save();
    canvas.clipPath(Path()..addOval(faceRect));
    for (final (path, _) in layers) {
      canvas.drawPath(
        path.shift(Offset(0, lift)),
        Paint()
          ..color = Color.fromRGBO(0, 0, 0, 0.10 + 0.12 * raise)
          ..maskFilter = ui.MaskFilter.blur(ui.BlurStyle.normal, r * (0.035 + 0.03 * raise)),
      );
    }
    canvas.restore();
    canvas.save();
    canvas.translate(c.dx, c.dy);
    canvas.scale(scale);
    canvas.translate(-c.dx, -c.dy);
    for (final (path, paint) in layers) {
      canvas.drawPath(path, paint);
    }
    canvas.restore();
  }

  /// The glyph layer(s) of [app] around the face centre [c], radius [r].
  List<(Path, Paint)> _foreground(Offset c, double r) {
    // The captured glyphs are white a little short of opaque (lum 235 to
    // 245 on the coloured discs).
    Paint glyph(Rect box, [Color top = const Color(0xF7FFFFFF), Color bottom = const Color(0xEDF2F2F5)]) =>
        Paint()..shader = ui.Gradient.linear(box.topCenter, box.bottomCenter, <Color>[top, bottom]);
    Path place(Path p, double grid, double boxR) {
      final k = 2 * boxR / grid;
      final m = Matrix4.identity()
        ..translateByDouble(c.dx - boxR, c.dy - boxR, 0, 1)
        ..scaleByDouble(k, k, 1, 1);
      return p.transform(m.storage);
    }

    Path brand(double boxR) => place(_brandPath(app)!, 24, boxR);
    (Path, Paint) symbol(GlassIcons icon, double boxR) {
      final p = place(GlassIconPainter.glyphPath(icon)!, 56, boxR);
      return (p, glyph(Rect.fromCircle(center: c, radius: boxR)));
    }

    switch (app) {
      case OrionApp.instagram:
      case OrionApp.youtube:
      case OrionApp.x:
      case OrionApp.docs:
        final boxR = switch (app) {
          OrionApp.youtube => r * 0.6,
          OrionApp.x => r * 0.46,
          OrionApp.docs => r * 0.56,
          _ => r * 0.54,
        };
        return <(Path, Paint)>[(brand(boxR), glyph(Rect.fromCircle(center: c, radius: boxR)))];
      case OrionApp.music:
        final boxR = r * 0.58;
        final box = Rect.fromCircle(center: c, radius: boxR);
        return <(Path, Paint)>[
          (brand(boxR), Paint()..shader = ui.Gradient.linear(box.topCenter, box.bottomCenter, const <Color>[Color(0xFFFF2D44), Color(0xFFE5001E)])),
        ];
      case OrionApp.settings:
        return <(Path, Paint)>[symbol(GlassIcons.gear, r * 0.66)];
      case OrionApp.browser:
        return <(Path, Paint)>[symbol(GlassIcons.compass, r * 0.72)];
      case OrionApp.files:
        return <(Path, Paint)>[symbol(GlassIcons.folder, r * 0.64)];
      case OrionApp.keyboard:
        return <(Path, Paint)>[symbol(GlassIcons.keyboard, r * 0.66)];
      case OrionApp.environments:
        return <(Path, Paint)>[symbol(GlassIcons.environments, r * 0.6)];
      case OrionApp.photos:
        // A photo stack in a warm-to-cool gradient on the white disc.
        final boxR = r * 0.64;
        final box = Rect.fromCircle(center: c, radius: boxR);
        final (p, _) = symbol(GlassIcons.photo, boxR);
        return <(Path, Paint)>[
          (
            p,
            Paint()
              ..shader = ui.Gradient.linear(box.topLeft, box.bottomRight, const <Color>[
                Color(0xFFFFB02E),
                Color(0xFFFF4F7B),
                Color(0xFF8B5CF6),
                Color(0xFF2FA8FF),
              ], const <double>[0, 0.35, 0.68, 1]),
          ),
        ];
      case OrionApp.notes:
        // A sheet of paper with ruled lines under a yellow header band.
        final page = Rect.fromCenter(center: c + Offset(0, r * 0.02), width: r * 0.98, height: r * 1.16);
        final corner = Radius.circular(r * 0.1);
        final sheet = Path()..addRRect(RRect.fromRectAndRadius(page, corner));
        final band = Path()
          ..addRRect(RRect.fromRectAndCorners(Rect.fromLTWH(page.left, page.top, page.width, page.height * 0.2), topLeft: corner, topRight: corner));
        final lines = Path();
        for (var k = 0; k < 3; k++) {
          final y = page.top + page.height * (0.44 + k * 0.17);
          lines.addRect(Rect.fromLTWH(page.left + page.width * 0.12, y, page.width * 0.76, r * 0.03));
        }
        return <(Path, Paint)>[
          (sheet, glyph(page, const Color(0xFFFBF8EC), const Color(0xFFF2EEDD))),
          (band, Paint()..color = const Color(0xFFF2C94C)),
          (lines, Paint()..color = const Color(0x40594A1A)),
        ];
      case OrionApp.orion:
        final box = Rect.fromCircle(center: c, radius: r * 0.46);
        return <(Path, Paint)>[(orionStarPath(box), glyph(box, const Color(0xFFFFFFFF), const Color(0xFFE2F4F3)))];
    }
  }

  @override
  bool shouldRepaint(AppIconPainter old) => old.app != app || old.raise != raise;
}
