import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/app/hand_models.dart';
import 'package:orion_vision/core/hand_geometry.dart';
import 'package:orion_vision/core/hand_replay.dart';
import 'package:orion_vision/core/hand_tracker.dart';
import 'package:orion_vision/core/hand_tunables.dart';
import 'package:orion_vision/core/input.dart';
import 'package:orion_vision/core/synthetic_hand.dart';
import 'package:vector_math/vector_math_64.dart' show Vector3;

/// The trained hand models' Dart side: every switch
/// off by default and the hands exactly as before with them off (even with
/// model output in the frames); the pinch classifier's fusion with the rule
/// in each mode; the switches over `hands:set` and in hands_tunables.json.

const k = CameraIntrinsics(fx: 417.0, fy: 417.0, cx: 320, cy: 180, width: 640, height: 360);

/// A hand held open, then the fingers closed for [closeFrames] frames and
/// opened again, at 30 Hz; [closed] how closed (0 open, 1 the tips together).
List<HandFrame> sequence({double closed = 1.0, int openFrames = 20, int closeFrames = 15, int seed = 5}) {
  final b = TrackBuilder(k: k, hz: 30, imageNoisePx: 0.6, worldNoiseM: 0.001, seed: seed);
  final target = Vector3(0.02, -0.05, 1.2);
  void at(double p) => b.emit([b.hand(pinchHead: b.aimPoint(target, 0.35, b.head), pinch: p)]);
  for (var i = 0; i < openFrames; i++) {
    at(0);
  }
  for (var i = 0; i < closeFrames; i++) {
    at(closed * (i < 4 ? (i + 1) / 4 : 1));
  }
  for (var i = 0; i < 15; i++) {
    at(0);
  }
  return b.frames;
}

/// The frames with the classifier's output: down on frames [down] (press on
/// its first, release on the frame after its last).
List<HandFrame> withModel(List<HandFrame> frames, Set<int> down, {double pDown = 0.9, double pUp = 0.05}) {
  return [
    for (var i = 0; i < frames.length; i++)
      HandFrame(
        hands: [
          for (final h in frames[i].hands)
            RawHand(
              label: h.label,
              score: h.score,
              image: h.image,
              imageZ: h.imageZ,
              world: h.world,
              model: HandModelOut(
                src: 'mediapipe',
                pinchP: down.contains(i) ? pDown : pUp,
                pinchDown: down.contains(i),
                pinchPress: down.contains(i) && !down.contains(i - 1),
                pinchRelease: !down.contains(i) && down.contains(i - 1),
                pinchOn: 0.7,
                pinchModel: 'pinch-v2',
              ),
            ),
        ],
        tMs: frames[i].tMs,
        width: frames[i].width,
        height: frames[i].height,
        captureUs: frames[i].captureUs,
        head: frames[i].head,
      ),
  ];
}

({List<bool> pinching, List<Map<String, Object?>> events, HandTracker tracker}) run(List<HandFrame> frames, HandTunables t) {
  final tracker = HandTracker(InputHub(), tunables: t, drawIntrinsics: (w, h) => k.scaledTo(w, h), nowUs: () => null);
  final events = <Map<String, Object?>>[];
  tracker.onPinchModel = events.add;
  final out = <bool>[];
  for (final f in frames) {
    final s = tracker.ingest(f);
    out.add(s.isNotEmpty && s.first.pinching);
  }
  return (pinching: out, events: events, tracker: tracker);
}

int presses(List<bool> p) {
  var n = 0;
  for (var i = 0; i < p.length; i++) {
    if (p[i] && (i == 0 || !p[i - 1])) n++;
  }
  return n;
}

void main() {
  test('every switch is off by default and saved with the tunables', () {
    final t = HandTunables();
    expect(t.pinchModel, 'rule');
    expect(t.handMask, 'capsule');
    expect(t.handDetector, 'palm');
    expect(t.handModel, 'mediapipe');
    expect(t.handModelsOn, isFalse);
    expect(t.set('pinchModel', 'fused'), isTrue);
    expect(t.set('handMask', 'unet_v1'), isTrue);
    expect(t.set('handDetector', 'palm_then_det'), isTrue);
    expect(t.set('handModel', 'mp_ft_cpu'), isTrue);
    expect(t.set('pinchModelSens', '0.8'), isTrue);
    expect(t.handModelsOn, isTrue);
    final back = HandTunables()..apply(t.toJson());
    expect(back.handModelsConfig(), t.handModelsConfig());
    // Unknown values are refused; the setting stays.
    back.set('handModel', 'nonsense');
    expect(back.handModel, 'mp_ft_cpu');
    // A hands_tunables.json from before the switches existed: all off.
    final old = HandTunables()..apply({'pinchOnRatio': 0.3});
    expect(old.handModelsOn, isFalse);
  });

  test('with the switch off, model output in the frames changes nothing', () {
    for (final seed in [1, 2, 3]) {
      final frames = sequence(seed: seed);
      final plain = run(frames, HandTunables());
      // The classifier "down" at odd frames: ignored with the switch off.
      final noisy = run(withModel(frames, {for (var i = 5; i < 40; i += 3) i}), HandTunables());
      expect(noisy.pinching, plain.pinching, reason: 'seed $seed');
      expect(noisy.events, isEmpty);
      expect(presses(plain.pinching), 1, reason: 'the rule presses the closed fingers');
    }
  });

  test('shadow mode: the rule decides, the classifier is only logged', () {
    final frames = sequence();
    final plain = run(frames, HandTunables());
    final shadow = run(withModel(frames, {28, 29, 30, 31, 32, 33}), HandTunables()..pinchModel = 'shadow');
    expect(shadow.pinching, plain.pinching);
    expect(shadow.events.map((e) => e['kind']), contains(anyOf('shadow_both', 'shadow_model_only', 'shadow_rule_only')));
  });

  test('tcn mode: the classifier presses a pinch the rule misses, and its release lets go', () {
    // Fingers only half closed: the ratio never reaches the rule's threshold.
    final frames = sequence(closed: 0.45);
    expect(presses(run(frames, HandTunables()).pinching), 0, reason: 'the rule alone does not press');
    final down = {for (var i = 24; i < 34; i++) i};
    final r = run(withModel(frames, down), HandTunables()..pinchModel = 'tcn');
    expect(presses(r.pinching), 1);
    expect(r.pinching[24], isTrue, reason: 'pressed on the classifier\'s press frame');
    for (var i = 24; i < 34; i++) {
      expect(r.pinching[i], isTrue, reason: 'held while the classifier is down (frame $i)');
    }
    expect(r.pinching[34], isFalse, reason: 'released by the classifier');
    final press = r.events.firstWhere((e) => e['kind'] == 'press');
    expect(press['by'], 'model');
    expect(press['p'], 0.9);
    expect(r.tracker.lastPinchBy, 'model');
  });

  test('tcn mode: a press at a wide ratio is held for a drag', () {
    // Fingers barely closed: the ratio stays over the release threshold's cap.
    final frames = sequence(closed: 0.2, closeFrames: 25);
    final down = {for (var i = 22; i < 44; i++) i};
    final r = run(withModel(frames, down), HandTunables()..pinchModel = 'tcn');
    expect(presses(r.pinching), 1);
    for (var i = 22; i < 44; i++) {
      expect(r.pinching[i], isTrue, reason: 'frame $i');
    }
  });

  test('a press lost on its first frame is still taken (latched per down episode)', () {
    final frames = sequence(closed: 0.45);
    final m = withModel(frames, {for (var i = 24; i < 34; i++) i});
    // The press frame comes without the classifier's fields (the models let it through).
    m[24] = frames[24];
    final r = run(m, HandTunables()..pinchModel = 'tcn');
    expect(presses(r.pinching), 1);
    expect(r.pinching[25], isTrue);
  });

  test('tcn mode: frames without the classifier do not let the rule press while it is live; after a fallback the rule presses', () {
    final frames = sequence();
    // Live classifier, up, then its fields missing on the closing frames: no press.
    final m = withModel(frames, const {});
    for (var i = 20; i < 35; i++) {
      m[i] = frames[i];
    }
    expect(presses(run(m, HandTunables()..pinchModel = 'tcn').pinching), 0);
    // No classifier at all (it fell back to the current path): the rule presses.
    expect(presses(run(frames, HandTunables()..pinchModel = 'tcn').pinching), 1);
  });

  test('tcn mode: the rule alone does not press', () {
    final frames = sequence();
    final r = run(withModel(frames, const {}), HandTunables()..pinchModel = 'tcn');
    expect(presses(r.pinching), 0);
  });

  test('fused mode: either presses; a press the classifier also has is "both"', () {
    final frames = sequence();
    final ruleOnly = run(withModel(frames, const {}), HandTunables()..pinchModel = 'fused');
    expect(presses(ruleOnly.pinching), 1);
    expect(ruleOnly.events.firstWhere((e) => e['kind'] == 'press')['by'], 'rule');
    final both = run(withModel(frames, {for (var i = 20; i < 36; i++) i}), HandTunables()..pinchModel = 'fused');
    expect(presses(both.pinching), 1);
    expect(both.events.firstWhere((e) => e['kind'] == 'press')['by'], anyOf('model', 'both'));
  });

  test('a near miss of the classifier is logged', () {
    final frames = sequence(closed: 0.3);
    final m = withModel(frames, const {});
    final f = m[30];
    final h = f.hands.first;
    m[30] = HandFrame(
      hands: [RawHand(label: h.label, score: h.score, image: h.image, world: h.world, model: const HandModelOut(pinchP: 0.2, pinchNear: 0.6, pinchOn: 0.7))],
      tMs: f.tMs,
      width: f.width,
      height: f.height,
      captureUs: f.captureUs,
      head: f.head,
    );
    final r = run(m, HandTunables()..pinchModel = 'fused');
    expect(r.events.where((e) => e['kind'] == 'near_miss').length, 1);
  });

  test('the model fields survive the view mapping and the recording', () {
    const out = HandModelOut(src: 'lm_mp2', pinchP: 0.42, pinchDown: true, pinchPress: true, pinchOn: 0.7, pinchModel: 'pinch-v2');
    final h = RawHand.fromMap({
      'landmarks': List<double>.filled(63, 0.5),
      'hand': 'Right',
      'score': 0.9,
      ...out.toJson(),
    });
    expect(h.model?.src, 'lm_mp2');
    expect(h.model?.pinchP, 0.42);
    expect(h.model?.pinchPress, isTrue);
    // A hand without them has none, and records as before.
    final plain = RawHand.fromMap({'landmarks': List<double>.filled(63, 0.5), 'hand': 'Right', 'score': 0.9});
    expect(plain.model, isNull);
    expect(plain.toJson().keys, ['hand', 'score', 'landmarks']);
  });

  test('the metrics row has nothing of the models while they are off', () {
    final t = HandTunables();
    final b = HandModelsBridge(t);
    expect(b.metrics(), isEmpty);
    t.pinchModel = 'fused';
    expect(b.metrics()['pinch_mode'], 'fused');
  });
}
