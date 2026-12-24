import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/core/hand_geometry.dart';
import 'package:orion_vision/core/hand_replay.dart';
import 'package:orion_vision/core/hand_tracker.dart';
import 'package:orion_vision/core/input.dart';
import 'package:orion_vision/core/viewer.dart';
import 'package:orion_vision/core/window_manager.dart';
import 'package:orion_vision/shell/pointer_synth.dart';
import 'package:orion_vision/shell/scene.dart';
import 'package:orion_vision/windows/window_manager_impl.dart';
import 'package:vector_math/vector_math_64.dart' show Vector3;

import 'synthetic_hand.dart';

void main() {
  test('a hand reappearing beyond its own hold never inherits an old pinch', () {
    final hub = InputHub();
    final k = CameraIntrinsics.fromHfov(75, 640, 360);
    final tracker = HandTracker(hub, drawIntrinsics: (w, h) => k.scaledTo(w, h), nowUs: () => null);
    final b = TrackBuilder(k: k, hz: 10);
    final target = Vector3(0, 0, 1.2);
    b.hold(target, 500);
    b.hold(target, 400, pinch: 1);
    for (final f in b.frames) {
      tracker.ingestLive(f);
    }
    final old = hub.hands.value.single;
    expect(old.pinching, isTrue);
    expect(tracker.presses, 1);

    // A missing result followed by a nearby hand before the *global* R13
    // 500ms watchdog, but beyond this individual hand's 250ms dropout hold.
    tracker.ingestLive(HandFrame(
      hands: const [], tMs: 0, width: 640, height: 360,
      captureUs: old.captureUs + 100000, head: b.head,
    ));
    expect(hub.hands.value.single, same(old), reason: 'short hold still works');
    final closed = b.hand(pinchHead: b.aimPoint(target, .42, b.head), pinch: 1);
    tracker.ingestLive(HandFrame(
      hands: [closed], tMs: 0, width: 640, height: 360,
      captureUs: old.captureUs + 300000, head: b.head,
    ));
    final next = hub.hands.value.single;
    expect(next.id, isNot(old.id));
    expect(next.pinching, isFalse, reason: 'new closed hand is unarmed');
    expect(tracker.presses, 1);
    tracker.stop();
    hub.dispose();
  });

  test('a continuously seen hand at slow cadence keeps its track', () {
    final hub = InputHub();
    final k = CameraIntrinsics.fromHfov(75, 640, 360);
    final tracker = HandTracker(hub, drawIntrinsics: (w, h) => k.scaledTo(w, h), nowUs: () => null);
    final b = TrackBuilder(k: k, hz: 3);
    b.hold(Vector3(0, 0, 1.2), 1500);
    final ids = <int>{};
    for (final f in b.frames) {
      tracker.ingestLive(f);
      ids.add(hub.hands.value.single.id);
    }
    expect(ids, hasLength(1), reason: 'slow continuous results are not dropouts');
    expect(hub.hands.value.single.armed, isTrue);
    tracker.stop();
    hub.dispose();
  });

  testWidgets('held dropout samples never dispatch duplicate touch moves', (tester) async {
    final rig = await _PointerRig.create(tester);
    try {
      final first = _hand(1, 0, true);
      final moved = _hand(1, .15, true);
      rig.hub.hands.value = [first];
      rig.hub.hands.value = [moved];
      expect(rig.events.whereType<PointerMoveEvent>(), hasLength(1));
      rig.hub.hands.value = [moved]; // same state, exactly as HandTracker's short hold
      rig.hub.hands.value = [moved];
      expect(rig.events.whereType<PointerMoveEvent>(), hasLength(1));
      rig.hub.hands.value = [_hand(1, .15, false)];
      expect(rig.events.whereType<PointerUpEvent>(), hasLength(1));
    } finally {
      rig.dispose();
    }
  });

  testWidgets('loss cancels the old contact before admitting a new pinch in the same frame', (tester) async {
    final rig = await _PointerRig.create(tester);
    try {
      rig.hub.hands.value = [_hand(1, 0, true), _hand(2, .12, false)];
      rig.hub.hands.value = [_hand(2, .12, true)];
      final contactEvents = rig.events.where((e) => e is PointerDownEvent || e is PointerCancelEvent).toList();
      expect(contactEvents.map((event) => event.runtimeType), [PointerDownEvent, PointerCancelEvent, PointerDownEvent]);
      expect(contactEvents.first.pointer, contactEvents[1].pointer);
      expect(contactEvents.last.pointer, isNot(contactEvents.first.pointer));
      expect(rig.taps, 0, reason: 'cancelling a lost hand must not activate a widget');
      rig.hub.hands.value = [_hand(2, .12, false)];
      expect(rig.events.whereType<PointerUpEvent>(), hasLength(1));
      expect(rig.taps, 1, reason: 'the new pinch activates exactly once');
    } finally {
      rig.dispose();
    }
  });

  testWidgets('poke arming cannot transfer from one plane to another', (tester) async {
    final rig = await _PointerRig.create(tester);
    try {
      WorldPlane plane(String id) => WorldPlane(
        id: id, centre: Vector3(0, 0, .6), right: Vector3(1, 0, 0),
        up: Vector3(0, 1, 0), widthM: .3, heightM: .3,
      );
      rig.registry.planes['first'] = plane('first');
      for (var i = 0; i < 3; i++) {
        rig.hub.hands.value = [_pokeHand(.56)];
      }
      rig.registry.planes
        ..clear()
        ..['second'] = plane('second');
      rig.hub.hands.value = [_pokeHand(.61)];
      expect(rig.events.whereType<PointerDownEvent>(), isEmpty);
      for (var i = 0; i < 3; i++) {
        rig.hub.hands.value = [_pokeHand(.56)];
      }
      rig.hub.hands.value = [_pokeHand(.61)];
      expect(rig.events.whereType<PointerDownEvent>(), hasLength(1));
    } finally {
      rig.dispose();
    }
  });

  testWidgets('retained dropout breaks a pending poke approach', (tester) async {
    final rig = await _PointerRig.create(tester);
    try {
      rig.registry.planes['first'] = WorldPlane(
        id: 'first', centre: Vector3(0, 0, .6), right: Vector3(1, 0, 0),
        up: Vector3(0, 1, 0), widthM: .3, heightM: .3,
      );
      for (var i = 0; i < 2; i++) {
        rig.hub.hands.value = [_pokeHand(.56)];
      }
      final old = _pokeHand(.56);
      rig.hub.hands.value = [old];
      rig.hub.hands.value = [old]; // retained HandState during missing result
      rig.hub.hands.value = [_pokeHand(.61)];
      expect(rig.events.whereType<PointerDownEvent>(), isEmpty);
    } finally {
      rig.dispose();
    }
  });

  testWidgets('an active poke cancels if its plane disappears, never transferring to another plane', (tester) async {
    final rig = await _PointerRig.create(tester);
    try {
      WorldPlane plane(String id) => WorldPlane(
        id: id, centre: Vector3(0, 0, .6), right: Vector3(1, 0, 0),
        up: Vector3(0, 1, 0), widthM: .3, heightM: .3,
      );
      rig.registry.planes['first'] = plane('first');
      for (var i = 0; i < 3; i++) {
        rig.hub.hands.value = [_pokeHand(.56)];
      }
      rig.hub.hands.value = [_pokeHand(.61)];
      expect(rig.events.whereType<PointerDownEvent>(), hasLength(1));
      rig.registry.planes
        ..clear()
        ..['second'] = plane('second');
      rig.hub.hands.value = [_pokeHand(.61)];
      expect(rig.events.whereType<PointerCancelEvent>(), hasLength(1));
      expect(rig.events.whereType<PointerMoveEvent>(), isEmpty);
      expect(rig.events.whereType<PointerUpEvent>(), isEmpty);
      expect(rig.taps, 0);
    } finally {
      rig.dispose();
    }
  });

  testWidgets('withdrawing outside the hover band releases the same captured poke', (tester) async {
    final rig = await _PointerRig.create(tester);
    try {
      rig.registry.planes['first'] = WorldPlane(
        id: 'first', centre: Vector3(0, 0, .6), right: Vector3(1, 0, 0),
        up: Vector3(0, 1, 0), widthM: .3, heightM: .3,
      );
      for (var i = 0; i < 3; i++) {
        rig.hub.hands.value = [_pokeHand(.56)];
      }
      rig.hub.hands.value = [_pokeHand(.61)];
      expect(rig.events.whereType<PointerDownEvent>(), hasLength(1));
      rig.hub.hands.value = [_pokeHand(.50)];
      expect(rig.events.whereType<PointerUpEvent>(), hasLength(1));
      expect(rig.events.whereType<PointerCancelEvent>(), isEmpty);
    } finally {
      rig.dispose();
    }
  });

  for (final spread in [false, true]) {
    testWidgets('close-angle second pinch waits for valid scale or open (spread=$spread)', (tester) async {
      final rig = await _PointerRig.create(tester);
      try {
        await rig.wm.open(WindowSpec(
          id: 'scale-pad', title: 'Scale pad', kind: WindowKind.widget,
          texturePx: const Size(600, 400), widthM: .5,
          anchor: const WindowAnchor(yaw: 0, pitch: 0, distanceM: 1.2),
          content: (_) => const SizedBox(),
        ));
        rig.registry.planes['scale-pad'] = WorldPlane(
          id: 'scale-pad', centre: Vector3(0, 0, 1.2),
          right: Vector3(1, 0, 0), up: Vector3(0, 1, 0),
          widthM: .5, heightM: .3,
        );
        rig.hub.hands.value = [_hand(1, 0, true), _hand(2, .01, false)];
        expect(rig.hub.handPointers.value.first.windowId, 'scale-pad');
        rig.hub.hands.value = [_hand(1, 0, true), _hand(2, .01, true)];
        expect(rig.events.whereType<PointerDownEvent>(), hasLength(1));
        expect(rig.events.whereType<PointerCancelEvent>(), isEmpty);
        if (spread) {
          rig.hub.hands.value = [_hand(1, 0, true), _hand(2, .08, true)];
          expect(rig.events.whereType<PointerCancelEvent>(), hasLength(1),
              reason: 'both hands can start scale after sufficient separation');
          rig.hub.hands.value = [_hand(1, 0, true), _hand(2, .16, true)];
          expect(rig.wm.byId('scale-pad')!.widthM, greaterThan(.5));
        }
        rig.hub.hands.value = [_hand(1, 0, false), _hand(2, .01, true)];
        expect(rig.events.whereType<PointerDownEvent>(), hasLength(1),
            reason: 'closed secondary hand cannot fire on owner release');
        rig.hub.hands.value = [_hand(2, .01, false)];
        rig.hub.hands.value = [_hand(2, .01, true)];
        expect(rig.events.whereType<PointerDownEvent>(), hasLength(2),
            reason: 'a genuine new pinch still works');
      } finally {
        rig.dispose();
      }
    });
  }

  testWidgets('stopping PointerSynth cancels an active contact exactly once', (tester) async {
    final rig = await _PointerRig.create(tester);
    try {
      rig.hub.hands.value = [_hand(1, 0, true)];
      expect(rig.events.whereType<PointerDownEvent>(), hasLength(1));
      expect(rig.hub.pinching.value, isTrue);
      rig.synth.stop(); // Runtime stops synth before tracker sends empty hands.
      expect(rig.events.whereType<PointerCancelEvent>(), hasLength(1));
      expect(rig.events.whereType<PointerUpEvent>(), isEmpty);
      expect(rig.hub.pinching.value, isFalse);
      expect(rig.hub.handPointers.value, isEmpty);
      expect(rig.hub.pointerPosition.value, isNull);
      expect(rig.taps, 0);
      rig.synth.stop();
      rig.hub.hands.value = const [];
      expect(rig.events.whereType<PointerCancelEvent>(), hasLength(1));
    } finally {
      rig.dispose();
    }
  });

  testWidgets('a second blocked pinch in empty space never fires on owner release', (tester) async {
    final rig = await _PointerRig.create(tester);
    try {
      rig.hub.hands.value = [_hand(1, 0, true), _hand(2, .12, false)];
      rig.hub.hands.value = [_hand(1, 0, true), _hand(2, .12, true)];
      rig.hub.hands.value = [_hand(1, 0, false), _hand(2, .12, true)];
      expect(rig.events.whereType<PointerDownEvent>(), hasLength(1));
      expect(rig.taps, 1);
      rig.hub.hands.value = [_hand(2, .12, false)];
      rig.hub.hands.value = [_hand(2, .12, true)];
      expect(rig.events.whereType<PointerDownEvent>(), hasLength(2));
      rig.hub.hands.value = [_hand(2, .12, false)];
      expect(rig.events.whereType<PointerUpEvent>(), hasLength(2));
      expect(rig.taps, 2);
    } finally {
      rig.dispose();
    }
  });
}

HandState _hand(int id, double x, bool pinching) => HandState(
  hand: id == 1 ? Handedness.right : Handedness.left,
  id: id,
  landmarks: List<Offset>.filled(21, const Offset(.5, .5)),
  pinch: pinching ? 1 : 0,
  pinching: pinching,
  timestampMs: 0,
  rayOrigin: (x: 0, y: 0, z: 0),
  rayDir: (x: x, y: 0, z: 1),
);

HandState _pokeHand(double z) => HandState(
  hand: Handedness.right,
  id: 1,
  landmarks: List<Offset>.filled(21, const Offset(.5, .5)),
  pinch: 0, pinching: false, timestampMs: 0,
  rayOrigin: (x: 0, y: 0, z: 0),
  rayDir: (x: 0, y: 0, z: 1),
  indexTipWorld: (x: 0, y: 0, z: z),
);

class _PointerRig {
  final InputHub hub = InputHub();
  final RegionRegistry registry = RegionRegistry();
  final List<PointerEvent> events = [];
  late final WindowManagerImpl wm;
  late final PointerSynth synth;
  late final PointerRoute route;
  int taps = 0;

  static Future<_PointerRig> create(WidgetTester tester) async {
    final rig = _PointerRig();
    await tester.pumpWidget(MaterialApp(home: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => rig.taps++,
      child: const SizedBox.expand(),
    )));
    final scene = SceneGeometry(
      eyeSize: const Size(441, 411), viewer: ViewerProfile.g10,
      screen: ScreenGeometry.s22Ultra, stereo: true, cameraAspect: 16 / 9,
      cameraHfovDeg: 75, fillPassthrough: true,
    );
    rig.wm = WindowManagerImpl(input: rig.hub, currentGaze: () => (0, 0));
    rig.synth = PointerSynth(hub: rig.hub, windows: rig.wm, registry: rig.registry, scene: () => scene)..start();
    rig.route = (event) {
      if (event.device == PointerSynth.handTouchDevice) rig.events.add(event);
    };
    GestureBinding.instance.pointerRouter.addGlobalRoute(rig.route);
    return rig;
  }

  void dispose() {
    hub.hands.value = const [];
    synth.stop();
    GestureBinding.instance.pointerRouter.removeGlobalRoute(route);
    wm.dispose();
    hub.dispose();
  }
}
