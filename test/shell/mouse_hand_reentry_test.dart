import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/core/hand_geometry.dart';
import 'package:orion_vision/core/input.dart';
import 'package:orion_vision/core/viewer.dart';
import 'package:orion_vision/core/window_manager.dart';
import 'package:orion_vision/shell/pointer_synth.dart';
import 'package:orion_vision/shell/scene.dart';
import 'package:orion_vision/windows/window_manager_impl.dart';

void main() {
  testWidgets('mouse return ignores stale opens and releases, but another hand can rearm independently', (tester) async {
    final hub = InputHub();
    final registry = RegionRegistry();
    final wm = WindowManagerImpl(input: hub, currentGaze: () => (0, 0));
    final scene = SceneGeometry(eyeSize: const Size(400, 300),
      viewer: ViewerProfile.g10, screen: ScreenGeometry.s22Ultra, stereo: false,
      cameraAspect: 16 / 9, cameraHfovDeg: 75, fillPassthrough: false);
    final synth = PointerSynth(hub: hub, windows: wm, registry: registry,
      scene: () => scene)..start();
    int downs = 0, taps = 0;
    await tester.pumpWidget(MaterialApp(home: Listener(
      onPointerDown: (_) => downs++,
      child: GestureDetector(onTap: () => taps++, behavior: HitTestBehavior.opaque,
        child: const SizedBox.expand()),
    )));
    HandState frame(int id, int t, {required bool pinching, bool armed = true}) =>
      HandState(hand: Handedness.right, id: id, timestampMs: t, captureUs: t * 1000,
        landmarks: List.filled(21, const Offset(0.5, 0.5)), pinch: pinching ? 1 : 0,
        pinching: pinching, armed: armed, rayOrigin: (x: 0.0, y: 0.0, z: 0.0),
        rayDir: (x: 0.0, y: 0.0, z: 1.0));
    final open = frame(1, 100, pinching: false);
    hub.hands.value = [open];
    hub.mouseActive.value = true;
    hub.mouseActive.value = false;
    hub.hands.value = [open]; // exact retained sample
    hub.hands.value = [frame(1, 100, pinching: false)]; // cloned, same capture
    final closed = frame(1, 101, pinching: true);
    hub.hands.value = [closed];
    hub.hands.value = [frame(1, 102, pinching: true)];
    expect(downs, 0, reason: 'no new physical open since mouse release');
    expect(taps, 0);
    // A second, genuinely open hand can acquire even when hand 1 is closed.
    hub.hands.value = [closed, frame(2, 103, pinching: false)];
    hub.hands.value = [closed, frame(2, 104, pinching: true)];
    expect(downs, 1);
    hub.hands.value = [closed, frame(2, 105, pinching: false)];
    await tester.pump();
    expect(taps, 1);
    // Hand 1 becomes genuinely open and can now make its own new click.
    hub.hands.value = [frame(1, 106, pinching: false)];
    hub.hands.value = [frame(1, 107, pinching: true)];
    hub.hands.value = [frame(1, 108, pinching: false)];
    await tester.pump();
    expect(taps, 2);
    synth.stop();
    wm.dispose();
    hub.dispose();
  });

  testWidgets('poke-only hand reenters without requiring an armed pinch ratio', (tester) async {
    final hub = InputHub();
    final registry = RegionRegistry()..planes['near'] = WorldPlane.fromAnchor(
      'near', (yaw: 0.0, pitch: 0.0, distanceM: 0.5), 0.3, 0.3);
    final wm = WindowManagerImpl(input: hub, currentGaze: () => (0, 0));
    final scene = SceneGeometry(eyeSize: const Size(400, 300),
      viewer: ViewerProfile.g10, screen: ScreenGeometry.s22Ultra, stereo: false,
      cameraAspect: 16 / 9, cameraHfovDeg: 75, fillPassthrough: false);
    final synth = PointerSynth(hub: hub, windows: wm, registry: registry,
      scene: () => scene)..start();
    int downs = 0, taps = 0;
    await tester.pumpWidget(MaterialApp(home: Listener(
      onPointerDown: (_) => downs++,
      child: GestureDetector(onTap: () => taps++, behavior: HitTestBehavior.opaque,
        child: const SizedBox.expand()),
    )));
    HandState frame(int t, double z) => HandState(hand: Handedness.right, id: 1,
      timestampMs: t, captureUs: t * 1000, landmarks: List.filled(21, const Offset(0.5, 0.5)),
      pinch: 0, pinching: false, armed: false, indexTipWorld: (x: 0.0, y: 0.0, z: z),
      rayOrigin: (x: 0.0, y: 0.0, z: 0.0), rayDir: (x: 0.0, y: 0.0, z: 1.0));
    final before = frame(100, 0.46);
    hub.hands.value = [before];
    hub.mouseActive.value = true;
    hub.mouseActive.value = false;
    for (var i = 0; i < 4; i++) {
      hub.hands.value = [before];
    }
    hub.hands.value = [frame(101, 0.51)];
    expect(downs, 0, reason: 'old near-surface samples cannot arm a poke');
    for (var t = 102; t <= 104; t++) {
      hub.hands.value = [frame(t, 0.46)];
    }
    hub.hands.value = [frame(105, 0.51)];
    expect(downs, 1);
    hub.hands.value = [frame(106, 0.46)];
    await tester.pump();
    expect(taps, 1);
    synth.stop();
    wm.dispose();
    hub.dispose();
  });
}
