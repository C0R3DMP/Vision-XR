import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:orion_glass/orion_glass.dart';

import '../core/viewer.dart';
import '../core/viewer_settings.dart';
import 'presentation.dart';
import 'scene.dart';
import 'settings_panel.dart';

/// Settings > Headset fit: the one-minute calibration in the headset, and
/// every lens number. All of it is live (the eyes redraw as a slider moves),
/// and saved to viewer.json.
///
/// The calibration:
/// 1. Size. Hold a hand out at arm's length; lift the headset's edge and
///    compare the hand in the image with the real one (or a table edge
///    running out of view). Drag Size until they match. It moves the field
///    of view, which scales the passthrough, the windows and the controls
///    together.
/// 2. Lens spacing. Set the headset's own IPD sliders first; then look at a
///    far corner of the room and move Lens spacing until the image is one,
///    sharp and restful (no double edges, no pull on the eyes).
abstract final class HeadsetFit {
  static const String label = 'Headset fit';

  /// Adds the section to Settings (once).
  static void register(ViewerSettings viewer, SceneGeometry? Function() scene, {
    Future<List<String>> Function()? report, bool Function()? nativeCamera,
  }) => SettingsPanel.register(
        SettingsSection(
          label: label,
          icon: GlassIcons.resize,
          color: const Color(0xFFFF9F0A),
          build: (context, r) => [
            if (report != null) _ViewReport(r, report),
            ...cards(r, viewer, scene,nativeCamera:nativeCamera?.call() ?? false),
          ],
        ),
      );

  static Future<void> _commit(ViewerSettings v, String what) async {
    await v.save();
  }

  /// The section's cards on the Settings rows.
  static List<Widget> cards(SettingsRows r, ViewerSettings v, SceneGeometry? Function() scene,
      {bool nativeCamera=false}) {
    final p = v.profile;
    void set(String key, double value) {
      final q = v.profile.withValue(key, value);
      if (q != null) v.update(q);
    }

    Widget slider(String label, double value, double min, double max, double step, void Function(double) apply, String what, {String? detail}) => _FitSlider(
          label: label,
          detail: detail,
          value: value,
          min: min,
          max: max,
          step: step,
          onChanged: apply,
          onCommit: () => _commit(v, what),
        );

    final current = scene();
    final preset = ViewerProfile.preset(p.name);
    final size = 100 * math.tan(preset.fovHalfDeg * math.pi / 180) / math.tan(p.fovHalfDeg * math.pi / 180);
    final fov = 2 * p.fovHalfDeg;
    final (fr, to) = ViewerProfile.ranges['fovHalfDeg']!;
    return [
      r.card([
        // Size: a smaller field of view draws everything larger, so the
        // slider runs over the negative angle (right is larger).
        slider(
          'Size ${size.toStringAsFixed(0)}% (field of view ${fov.toStringAsFixed(1)}°)',
          -fov,
          -2 * to,
          -2 * fr,
          1,
          (x) => set('fovHalfDeg', -x / 2),
          'size',
          detail: '1. Hold a hand out; match its image to the real hand',
        ),
        slider(
          'Lens spacing ${(p.interLensM * 1000).toStringAsFixed(1)} mm',
          p.interLensM * 1000,
          55,
          65,
          0.5,
          (x) => set('interLensM', x / 1000),
          'lens spacing',
          detail: '2. Look at a far corner; move until the image is one and restful',
        ),
      ]),
      r.card([
        r.button('Viewer', p.name.replaceFirst('VR Shinecon ', ''), () {
          final i = ViewerProfile.presets.indexWhere((e) => e.name == p.name);
          final next = ViewerProfile.presets[(i + 1) % ViewerProfile.presets.length];
          v.update(next.copyWith(visibleWidthM: p.visibleWidthM));
          _commit(v, 'viewer ${next.name}');
        }, detail: 'Retail figures to start from; the measured width is kept'),
        slider('Visible width ${(p.visibleWidthM * 1000).toStringAsFixed(1)} mm', p.visibleWidthM * 1000, 80, 160, 0.5,
            (x) => set('visibleWidthM', x / 1000), 'visible width'),
        slider('Screen to lens ${(p.screenToLensM * 1000).toStringAsFixed(1)} mm', p.screenToLensM * 1000, 25, 60, 0.5,
            (x) => set('screenToLensM', x / 1000), 'screen to lens'),
        slider('Lens curve k1 ${p.k1.toStringAsFixed(3)}', p.k1, 0, 0.6, 0.01, (x) => set('k1', x), 'k1',
            detail: 'Raise if straight lines bow out at the edges'),
        slider('Lens curve k2 ${p.k2.toStringAsFixed(3)}', p.k2, 0, 0.4, 0.01, (x) => set('k2', x), 'k2'),
        r.toggle('Lens correction', v.lensCorrection, (x) {
          v.lensCorrection = x;
          v.changed();
          _commit(v, 'lens correction ${x ? 'on' : 'off'}');
        }, detail: 'The barrel pre-distortion pass', save: false),
        slider('Controls ${(ShellScale.uiOf(v) * 44).toStringAsFixed(2)}° per button', ShellScale.uiOf(v), 0.02, 0.08, 0.002, (x) {
          v.uiDegPerPt = x;
          v.changed();
        }, 'controls size'),
      ]),
      r.card([
        r.info('Now', detail: _numbers(current)),
        if (current != null && current.stereo)
          for (final left in [true, false])
            r.info(left ? 'Left eye estimate' : 'Right eye estimate', detail: _coverage(current, left,nativeCamera:nativeCamera)),
        r.button('The viewer\'s own figures', 'Reset', () {
          final visible = v.profile.visibleWidthM;
          v.reset();
          v.update(v.profile.copyWith(visibleWidthM: visible));
          _commit(v, 'reset');
        }),
      ]),
    ];
  }

  // Static projection only. Sample the configured lens pass before testing
  // camera coverage. This ignores late rotation, overlays and frame content.
  static String _coverage(SceneGeometry s, bool left,{required bool nativeCamera}) {
    const n = 64;
    final eye = Offset.zero & s.eyeSize;
    final band = s.band(left);
    final warp = s.warp(left);
    final camera = s.cameraRect(left);
    var clipped = 0;
    var uncovered = 0;
    var recovered = 0;
    for (var y = 0; y < n; y++) {
      for (var x = 0; x < n; x++) {
        final p = Offset((x + 0.5) * eye.width / n, (y + 0.5) * eye.height / n);
        final source = warp?.sourceFor(p) ?? p;
        final outsideUi = !eye.contains(source);
        if (!band.contains(p) || (!nativeCamera && outsideUi)) {
          clipped++;
        } else if (!camera.contains(source)) {
          uncovered++;
        } else if (nativeCamera && outsideUi) {
          // R33 samples these real camera rays; they were previously
          // incorrectly attributed to the lens/UI crop. Static estimate only.
          recovered++;
        }
      }
    }
    String pct(int count) => '${(100 * count / (n * n)).round()}%';
    final base = 'Camera ${pct(n * n - clipped - uncovered)} · Lens crop ${pct(clipped)} · Camera gap ${pct(uncovered)}';
    return nativeCamera ? '$base · Old UI crop recovered ${pct(recovered)} (static)' : base;
  }

  static String _numbers(SceneGeometry? s) {
    if (s == null) return 'Waiting for display geometry';
    if (!s.stereo) return 'Stereo is off: the phone view has no lens';
    final mm = s.screen.logicalPxPerM / 1000;
    final w = s.eyeSize.width;
    final l = s.band(true), r = s.band(false);
    return 'Eyes ${(l.left / mm).toStringAsFixed(1)} to ${(l.right / mm).toStringAsFixed(1)} and '
        '${((r.left + w) / mm).toStringAsFixed(1)} to ${((r.right + w) / mm).toStringAsFixed(1)} mm, lenses at '
        '${(s.left.axis.dx / mm).toStringAsFixed(1)} and ${((s.right.axis.dx + w) / mm).toStringAsFixed(1)} mm; '
        'camera ${s.cameraHfovDeg.toStringAsFixed(1)}° H, viewer ${(2 * s.viewer.fovHalfDeg).toStringAsFixed(1)}° H; lens pass ${s.lensCorrection ? 'on' : 'off'}';
  }
}

/// A Settings slider row with a step button either side, for the last fine
/// touch with a pinch. Live while dragged; saved and logged on release.
class _FitSlider extends StatefulWidget {
  const _FitSlider({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.step,
    required this.onChanged,
    required this.onCommit,
    this.detail,
  });

  final String label;
  final String? detail;
  final double value, min, max, step;
  final ValueChanged<double> onChanged;
  final VoidCallback onCommit;

  @override
  State<_FitSlider> createState() => _FitSliderState();
}

class _FitSliderState extends State<_FitSlider> {
  void _to(double x) {
    widget.onChanged(x.clamp(widget.min, widget.max).toDouble());
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final theme = GlassTheme.of(context);
    final p = theme.palette;
    final w = widget;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(w.label, style: theme.typography.body, maxLines: 2, overflow: TextOverflow.ellipsis),
          ?(w.detail == null
              ? null
              : Text(w.detail!, style: theme.typography.footnote.copyWith(color: p.textSecondary), maxLines: 2, overflow: TextOverflow.ellipsis)),
          Row(
            children: [
              GlassButton(label: '−', onPressed: () {
                _to(w.value - w.step);
                w.onCommit();
              }),
              Expanded(
                child: SliderTheme(
                  data: SliderThemeData(activeTrackColor: p.text, inactiveTrackColor: p.thin, thumbColor: p.text, overlayColor: p.thin, trackHeight: 4),
                  child: Slider(
                    value: w.value.clamp(w.min, w.max).toDouble(),
                    min: w.min,
                    max: w.max,
                    onChanged: _to,
                    onChangeEnd: (_) => w.onCommit(),
                  ),
                ),
              ),
              GlassButton(label: '+', onPressed: () {
                _to(w.value + w.step);
                w.onCommit();
              }),
            ],
          ),
        ],
      ),
    );
  }
}

List<String> cameraFacts(Map stats, Map inventory, Set<String> arIds) {
  final ar = stats['mode'] == 'arcore';
  final view = stats['view'];
  String number(Object? x) => x is num && x.isFinite ? x.toStringAsFixed(2) : '?';
  final uv = stats['uvBounds'];
  return [
    if (ar) 'ARCore · tracking ${stats['tracking'] ?? '?'} · ID ${stats['cameraId'] ?? '?'}'
    else if (stats['mode']=='camerax') 'CameraX · rotation only · ID ${stats['cameraId'] ?? '?'}'
    else 'Camera unavailable',
    'ARCore rear IDs at startup · ${arIds.isEmpty ? 'unknown' : arIds.join(', ')}',
    if (ar && view is Map) 'Upright texture ${number(view['width'])} × ${number(view['height'])} · ${number(view['hfovDeg'])}° horizontal',
    if (ar && view is Map) 'fx/fy ${number(view['fx'])}/${number(view['fy'])} · centre ${number(view['cx'])}/${number(view['cy'])}',
    if (ar) 'UV bounds · ${uv is List ? uv.map(number).join(' ') : 'unknown'} · rotation ${stats['rotation'] ?? '?'}°',
    for (final c in (inventory['cameras'] as List? ?? const []).whereType<Map>())
      if (c['facing']=='back')
        'Rear ${c['id']} · ${c['logical']==true ? 'logical ${c['physicalIds']}' : c['logicalOf']!=null ? 'physical of ${c['logicalOf']}' : 'camera'} · sensor estimate ${number(c['hfovDeg'])}°',
    'IDs and sensor angles do not establish wide-angle tracking. Eye estimates below assume a still view.',
  ];
}

class _ViewReport extends StatefulWidget {
  const _ViewReport(this.rows,this.read);
  final SettingsRows rows;
  final Future<List<String>> Function() read;
  @override
  State<_ViewReport> createState()=>_ViewReportState();
}

class _ViewReportState extends State<_ViewReport> {
  List<String> lines=const [];
  bool busy=false;
  Future<void> read() async {
    if(busy) return;
    setState(()=>busy=true);
    try {
      lines=await widget.read().timeout(const Duration(seconds:5));
    } catch (_) {
      lines=const ['Camera information unavailable'];
    }
    if(mounted) setState(()=>busy=false);
  }
  @override
  Widget build(BuildContext context)=>widget.rows.card([
    widget.rows.button('Natural scale',busy?'Reading…':'Inspect',read,detail:'Read-only snapshot. No zoom or lens switch.'),
    for(final line in lines) widget.rows.info(line),
  ]);
}
