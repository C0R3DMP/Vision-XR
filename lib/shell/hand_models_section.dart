import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:orion_glass/orion_glass.dart';

import '../app/di.dart';
import 'developer_section.dart';
import 'settings_panel.dart';

/// What the trained hand models' cards read and change. [HandModelsControls.of]
/// binds it to the running app; tests give their own.
class HandModelsControls {
  HandModelsControls({
    required this.pinchModel,
    required this.setPinchModel,
    required this.pinchSens,
    required this.setPinchSens,
    required this.handMask,
    required this.setHandMask,
    required this.handDetector,
    required this.setHandDetector,
    required this.handModel,
    required this.setHandModel,
    required this.lab,
  });

  final String Function() pinchModel;
  final void Function(String) setPinchModel;
  final double Function() pinchSens;
  final void Function(double) setPinchSens;
  final String Function() handMask;
  final void Function(String) setHandMask;
  final String Function() handDetector;
  final void Function(String) setHandDetector;
  final String Function() handModel;
  final void Function(String) setHandModel;

  /// The live figures for the Hands lab.
  final HandsLabFigures Function() lab;

  factory HandModelsControls.of(OrionRuntime rt) {
    final t = rt.handTunables;
    // The same path as adb (`hands:set ...`): applied, saved and logged.
    Future<void> set(String kv) async {
      await rt.handsCommand('set $kv');
      await rt.handsCommand('save');
    }

    return HandModelsControls(
      pinchModel: () => t.pinchModel,
      setPinchModel: (v) {
        unawaited(set('pinchModel=$v'));
      },
      pinchSens: () => t.pinchModelSens,
      setPinchSens: (v) {
        unawaited(set('pinchModelSens=${v.toStringAsFixed(2)}'));
      },
      handMask: () => t.handMask,
      setHandMask: (v) {
        unawaited(set('handMask=$v'));
      },
      handDetector: () => t.handDetector,
      setHandDetector: (v) {
        unawaited(set('handDetector=$v'));
      },
      handModel: () => t.handModel,
      setHandModel: (v) {
        unawaited(set('handModel=$v'));
      },
      lab: () {
        final s = rt.handModels.stats;
        num? n(String k) => s[k] as num?;
        return HandsLabFigures(
          rateHz: rt.hands.rateHz,
          mediapipeMs: rt.hands.inferenceMs,
          lmModel: s['lmModel'] as String? ?? 'mediapipe',
          lmMs: n('lmMs'),
          pinchMs: n('pinchMs'),
          maskMs: n('maskMs'),
          detMs: n('detMs'),
          totalMs: n('totalMs'),
          pinchP: rt.hands.lastPinchP,
          pinchOn: (s['pinchOn'] as num?)?.toDouble() ?? (0.7 + (0.5 - t.pinchModelSens) * 0.4),
          lastPressBy: rt.hands.lastPinchBy,
          npu: s['npu'] as String? ?? 'off',
          maskGl: s['maskGl'] as String? ?? 'off',
          acquisitions: 'palm ${s['acqPalm'] ?? 0}, finder ${s['acqDet'] ?? 0}, model ${s['acqLm'] ?? 0}',
          fallbacks: (s['fallbacks'] as Map?)?.entries.map((e) => '${e.key}: ${e.value}').join('; ') ?? '',
          on: t.handModelsOn,
        );
      },
    );
  }
}

/// One reading of the Hands lab.
class HandsLabFigures {
  const HandsLabFigures({
    required this.rateHz,
    required this.mediapipeMs,
    required this.lmModel,
    required this.lmMs,
    required this.pinchMs,
    required this.maskMs,
    required this.detMs,
    required this.totalMs,
    required this.pinchP,
    required this.pinchOn,
    required this.lastPressBy,
    required this.npu,
    required this.maskGl,
    required this.acquisitions,
    required this.fallbacks,
    required this.on,
  });

  final double rateHz;
  final double mediapipeMs;
  final String lmModel;
  final num? lmMs, pinchMs, maskMs, detMs, totalMs;
  final double? pinchP;
  final double pinchOn;
  final String? lastPressBy;
  final String npu;
  final String maskGl;
  final String acquisitions;
  final String fallbacks;
  final bool on;
}

/// Settings > Developer: the trained hand models,
/// each switch off by default, and the Hands lab with their live figures.
abstract final class HandModelsSection {
  static bool _installed = false;

  /// Adds the cards to the Developer page once.
  static void install(OrionRuntime rt) {
    if (_installed) return;
    _installed = true;
    final c = HandModelsControls.of(rt);
    DeveloperSection.extraCards.add((r) => cards(r, c));
  }

  static const pinchModes = ['fused', 'tcn', 'shadow'];
  static const fingerModels = ['mediapipe', 'mp_ft_cpu', 'rtm_npu'];

  static String fingerName(String m) => switch (m) {
        'mp_ft_cpu' => 'lm-mp2 (CPU)',
        'rtm_npu' => 'lm-r2 (NPU)',
        _ => 'MediaPipe',
      };

  static List<Widget> cards(SettingsRows r, HandModelsControls c) {
    final pinch = c.pinchModel();
    final pinchOn = pinch != 'rule';
    return [
      r.card([
        r.toggle('New pinch detector', pinchOn, (v) => c.setPinchModel(v ? 'fused' : 'rule'),
            detail: 'A trained pinch classifier on the hand\'s last half second, with the current rule. Off: the rule alone', save: false),
        if (pinchOn)
          r.button('Pinch detector mode', pinch, () => c.setPinchModel(DeveloperSection.next(pinchModes, pinch)),
              detail: 'fused: the classifier or the rule presses; tcn: the classifier presses; shadow: the rule presses, the classifier is only logged. '
                  'A fast opening releases in every mode. Tap to change'),
        if (pinchOn)
          r.slider('Pinch detector sensitivity ${c.pinchSens().toStringAsFixed(2)}', c.pinchSens(), 0, 1, 10, c.setPinchSens),
        r.toggle('New hand outline', c.handMask() != 'capsule', (v) => c.setHandMask(v ? 'unet' : 'capsule'),
            detail: 'Your hand\'s edge from a trained mask model in place of the shape and skin colour. Off: as before', save: false),
        if (c.handMask() != 'capsule')
          r.button('Outline model', c.handMask() == 'unet_v1' ? 'mask-v1' : 'mask-v2', () => c.setHandMask(c.handMask() == 'unet' ? 'unet_v1' : 'unet'),
              detail: 'mask-v2: faster (1.7 ms on the laptop); mask-v1: a little more exact (int8). Tap to change'),
        r.toggle('Close-hand finder', c.handDetector() == 'palm_then_det', (v) => c.setHandDetector(v ? 'palm_then_det' : 'palm'),
            detail: 'When no hand is seen, a second detector trained on close and cut hands looks a few times a second. Off: MediaPipe\'s alone',
            save: false),
        r.button('New finger model', fingerName(c.handModel()), () => c.setHandModel(DeveloperSection.next(fingerModels, c.handModel())),
            detail: 'MediaPipe: as before; lm-mp2: the same model retrained on close and cut hands (CPU); '
                'lm-r2: the most exact, on the NPU (the NPU build only; otherwise lm-mp2 runs). Tap to change'),
      ]),
      r.card([HandsLab(c.lab)]),
    ];
  }
}

/// The Hands lab: live hand rate, the models' ms and the pinch probability,
/// twice a second.
class HandsLab extends StatefulWidget {
  const HandsLab(this.read, {super.key});
  final HandsLabFigures Function() read;

  @override
  State<HandsLab> createState() => _HandsLabState();
}

class _HandsLabState extends State<HandsLab> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  static String ms(num? v) => v == null ? '-' : '${v.toStringAsFixed(1)} ms';

  @override
  Widget build(BuildContext context) {
    final f = widget.read();
    final p = f.pinchP;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        GlassListRow(
          label: 'Hands lab',
          detail: 'Hands ${f.rateHz.toStringAsFixed(1)} Hz, MediaPipe ${f.mediapipeMs.toStringAsFixed(1)} ms'
              '${f.on ? ', models ${ms(f.totalMs)} a frame' : ' (every model off)'}',
          chevron: false,
        ),
        if (f.on)
          GlassListRow(
            label: 'Model ms',
            detail: 'fingers (${f.lmModel}) ${ms(f.lmMs)}, pinch ${ms(f.pinchMs)}, outline ${ms(f.maskMs)}, finder ${ms(f.detMs)}; '
                'NPU ${f.npu}; outline ${f.maskGl}',
            chevron: false,
          ),
        if (f.on)
          GlassListRow(label: 'Acquired by', detail: '${f.acquisitions}${f.fallbacks.isEmpty ? '' : '. Fallbacks: ${f.fallbacks}'}', chevron: false),
        if (p != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: _PinchBar(p: p, on: f.pinchOn, by: f.lastPressBy),
          ),
      ],
    );
  }
}

class _PinchBar extends StatelessWidget {
  const _PinchBar({required this.p, required this.on, required this.by});
  final double p;
  final double on;
  final String? by;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, box) {
      final w = box.maxWidth;
      return SizedBox(
        height: 28,
        child: Stack(children: [
          Positioned.fill(child: Container(color: const Color(0x33FFFFFF))),
          Positioned(left: 0, top: 0, bottom: 0, width: w * p.clamp(0.0, 1.0), child: Container(color: p >= on ? const Color(0xFF8FD3E8) : const Color(0xFFF4F4F5))),
          Positioned(left: w * on.clamp(0.0, 1.0) - 1, top: 0, bottom: 0, width: 2, child: Container(color: const Color(0xFFFF9F0A))),
          Positioned(
            right: 6,
            top: 4,
            child: Text('pinch ${p.toStringAsFixed(2)}${by == null ? '' : ', last press: $by'}',
                style: const TextStyle(fontSize: 14, color: Color(0xFF1C1C1E))),
          ),
        ]),
      );
    });
  }
}
