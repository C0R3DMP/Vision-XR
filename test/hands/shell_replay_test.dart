import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_glass/orion_glass.dart';
import 'package:orion_vision/core/hand_geometry.dart';
import 'package:orion_vision/core/hand_replay.dart';
import 'package:orion_vision/core/hand_tracker.dart';
import 'package:orion_vision/core/hand_tunables.dart';
import 'package:orion_vision/core/input.dart';
import 'package:orion_vision/core/viewer.dart';
import 'package:orion_vision/core/window_manager.dart';
import 'package:orion_vision/shell/eye_view.dart';
import 'package:orion_vision/shell/glass_adapter.dart';
import 'package:orion_vision/shell/head_locked.dart';
import 'package:orion_vision/shell/interaction.dart';
import 'package:orion_vision/shell/notes_panel.dart';
import 'package:orion_vision/shell/pointer_synth.dart';
import 'package:orion_vision/shell/ray_caster.dart';
import 'package:orion_vision/shell/scene.dart';
import 'package:orion_vision/windows/window_manager_impl.dart';
import 'package:vector_math/vector_math_64.dart' show Vector3;

import 'synthetic_hand.dart';

/// The shell's left eye with the glass chrome, the keyboard, the hand
/// tracker, the pointer synthesiser and the window interaction, driven by
/// synthetic hand tracks frame by frame: the whole path from landmarks to
/// the widget that receives the tap.
const _deg = math.pi / 180;
const _eye = Size(441, 411);
final _k = CameraIntrinsics.fromHfov(75, 640, 360);

class _Rig {
  _Rig({int hz = 30}) {
    wm = WindowManagerImpl(input: hub, currentGaze: () => (0, 0))..start();
    wm.registry = registry;
    wm.eyeSize = _eye;
    wm.chromeBuilder = (context, state, content) => GlassAdapter.chromeFor(wm, context, state, content);
    wm.shellTypeHandler = ShellFieldRouter.type;
    wm.shellKeyHandler = ShellFieldRouter.key;
    hub.keyboardHost = _Host(keyboard, hub);
    interaction = WindowInteraction(windows: wm, hub: hub, scene: () => scene, registry: registry);
    synth = PointerSynth(hub: hub, windows: wm, registry: registry, scene: () => scene, interaction: interaction, tunables: tunables, nowUs: () => null)
      ..start();
    tracker = HandTracker(hub, tunables: tunables, drawIntrinsics: (w, h) => _k.scaledTo(w, h), nowUs: () => null);
    builder = TrackBuilder(k: _k, hz: hz, imageNoisePx: 0.5, worldNoiseM: 0.0015);
  }

  final hub = InputHub();
  final registry = RegionRegistry();
  final keyboard = GlassKeyboardController();
  final tunables = HandTunables();
  final pose = ValueNotifier<HeadPose>(HeadPose.zero);
  final scene = SceneGeometry(
    eyeSize: _eye,
    viewer: ViewerProfile.g10,
    screen: ScreenGeometry.s22Ultra,
    stereo: true,
    cameraAspect: 16 / 9,
    cameraHfovDeg: 75,
    fillPassthrough: true,
  );
  late final WindowManagerImpl wm;
  late final WindowInteraction interaction;
  late final PointerSynth synth;
  late final HandTracker tracker;
  late final TrackBuilder builder;
  int played = 0;

  /// Drawn over the eye (the head-locked bars in their tests).
  Widget Function()? overlay;

  Widget app() => MaterialApp(
        home: OrionScope(
          windows: wm,
          input: hub,
          child: GlassApp(
            child: Stack(
              children: [
                Positioned(
                  left: 0,
                  top: 0,
                  child: AnimatedBuilder(
                    animation: Listenable.merge([wm, pose, keyboard]),
                    builder: (context, _) => EyeView(
                      isLeft: true,
                      scene: scene,
                      windows: wm,
                      hub: hub,
                      registry: registry,
                      interaction: interaction,
                      pose: pose.value,
                      cameraTextureId: null,
                      showSkeleton: false,
                      hud: null,
                      keyboard: keyboard,
                      background: const Color(0x00000000),
                    ),
                  ),
                ),
                if (overlay != null) Positioned(left: 0, top: 0, child: overlay!()),
              ],
            ),
          ),
        ),
      );

  /// Plays the frames the builder has made since the last call: each frame
  /// is drawn with its head pose, then its hands go through the tracker.
  Future<void> play(WidgetTester tester) async {
    final frames = builder.frames.sublist(played);
    played = builder.frames.length;
    await playFrames(tester, frames);
  }

  Future<void> playFrames(WidgetTester tester, List<HandFrame> frames) async {
    for (final f in frames) {
      if (f.head != null && (f.head!.yaw != pose.value.yaw || f.head!.pitch != pose.value.pitch)) {
        pose.value = f.head!;
        await tester.pump();
      }
      tracker.ingest(f);
      await tester.pump(const Duration(milliseconds: 33));
    }
  }

  /// The world point of a left eye px on a window's drawn plane.
  Vector3 worldAt(String windowId, Offset px) {
    final (o, d) = RayCaster.eyeRay(scene, px, registry.drawnPose);
    final hit = registry.planes[windowId]!.intersect(o, d);
    return hit!.point;
  }

  Vector3 worldOf(WidgetTester tester, Finder f, String windowId) => worldAt(windowId, tester.getCenter(f));

  void dispose() {
    synth.stop();
  }
}

class _Host implements KeyboardHost {
  _Host(this.controller, this.hub);
  final GlassKeyboardController controller;
  final InputHub hub;

  @override
  void showKeyboard(TextTarget t) => controller.show(
        CallbackKeyTarget(
          id: t.windowId,
          secure: t.secure,
          language: t.language,
          onKeyEvent: (e) {
            if (e.isText) {
              hub.keyboard.typeText(e.text!);
            } else if (e.control == GlassControlKey.space) {
              hub.keyboard.typeText(' ');
            } else if (e.control == GlassControlKey.backspace) {
              hub.keyboard.key(InputKey.backspace);
            }
          },
        ),
      );

  @override
  void hideKeyboard() => controller.hide();
}

Future<void> _fonts() async {
  Future<void> load(String family, List<String> files) async {
    final loader = FontLoader('packages/orion_glass/$family');
    for (final f in files) {
      final bytes = File('packages/orion_glass/fonts/$f').readAsBytesSync();
      loader.addFont(Future<ByteData>.value(ByteData.view(bytes.buffer)));
    }
    await loader.load();
  }

  await load('Inter', <String>['Inter-Variable.ttf']);
}

Widget _buttons(List<int> taps) => Center(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < 3; i++)
            Padding(
              padding: const EdgeInsets.all(10),
              child: GestureDetector(
                onTap: () => taps.add(i),
                child: Container(
                  key: ValueKey('button$i'),
                  width: 80,
                  height: 60,
                  color: const Color(0xFF334455),
                  alignment: Alignment.center,
                  child: Text('B$i'),
                ),
              ),
            ),
        ],
      ),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(_fonts);
  final webCalls = <MethodCall>[];

  setUp(() {
    webCalls.clear();
    NotesPanel.controller.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('orion/web'),
      (call) async {
        webCalls.add(call);
        return call.method == 'create' ? {'textureId': 7} : null;
      },
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockStreamHandler(
      const EventChannel('orion/web/events'),
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
  });

  // Live source stalls are not an ordinary pinch opening. Real PointerSynth
  // must dispatch cancel and leave the actual button unactivated.
  for (final monitorSilence in [false, true]) {
    testWidgets('live held pinch cancels on ${monitorSilence ? 'silence' : 'capture gap'}', (tester) async {
      final rig = _Rig(hz: 10);
      final b = rig.builder;
      final taps = <int>[];
      final events = <PointerEvent>[];
      void observe(PointerEvent e) {
        if (e is PointerDownEvent || e is PointerUpEvent || e is PointerCancelEvent) {
          events.add(e);
        }
      }
      GestureBinding.instance.pointerRouter.addGlobalRoute(observe);
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const handEvents = EventChannel('orion/hands');
      messenger.setMockStreamHandler(handEvents, MockStreamHandler.inline(onListen: (_, _) {}));
      try {
        await tester.pumpWidget(rig.app());
        await rig.wm.open(WindowSpec(
          id: 'pad', title: 'Pad', kind: WindowKind.widget,
          texturePx: const Size(900, 500), widthM: 0.55,
          anchor: const WindowAnchor(yaw: 25 * _deg, pitch: 0, distanceM: 1.2),
          content: (_) => _buttons(taps),
        ));
        rig.pose.value = const HeadPose(yaw: 12 * _deg, pitch: 0, roll: 0, timestampUs: 0);
        b.head = rig.pose.value;
        await tester.pump();
        await tester.pump();
        final target = rig.worldOf(tester, find.byKey(const ValueKey('button1')), 'pad');
        if (monitorSilence) {
          rig.tracker.start();
          await tester.pump();
        }
        Future<void> samples(int count, double pinch) async {
          b.hold(target, count * 100.0, pinch: pinch);
          while (rig.played < b.frames.length) {
            final frame = b.frames[rig.played++];
            rig.tracker.nowUs = () => frame.captureUs + 140000;
            rig.tracker.ingestLive(frame);
            await tester.pump(const Duration(milliseconds: 100));
          }
        }
        await samples(5, 0);
        await samples(4, 1);
        expect(taps, isEmpty);
        expect(events.whereType<PointerDownEvent>().length, 1);
        expect(rig.hub.pinching.value, isTrue);
        // Short silence is tolerated; an out-of-order event cannot refresh it.
        await tester.pump(const Duration(milliseconds: 150));
        expect(rig.hub.pinching.value, isTrue);
        rig.tracker.ingestLive(b.frames.last);
        if (monitorSilence) {
          await tester.pump(const Duration(milliseconds: 400));
          expect(rig.hub.pinching.value, isFalse);
          expect(events.whereType<PointerCancelEvent>().length, 1);
        }
        // Advance capture time independently; old implementation reused
        // the matched palm and generated a release instead of cancellation.
        b.tUs += 700000;
        await samples(4, 0);
        expect(events.whereType<PointerCancelEvent>().length, 1);
        expect(events.whereType<PointerUpEvent>(), isEmpty);
        expect(taps, isEmpty);
        await samples(4, 1);
        await samples(4, 0);
        expect(taps, [1]);
        expect(events.whereType<PointerUpEvent>().length, 1);
      } finally {
        rig.tracker.stop();
        await tester.pump();
        HandClock.instance.stop();
        GestureBinding.instance.pointerRouter.removeGlobalRoute(observe);
        messenger.setMockStreamHandler(handEvents, null);
        await tester.pumpWidget(const SizedBox.shrink());
        rig.dispose();
        rig.wm.dispose();
        rig.hub.dispose();
        rig.pose.dispose();
        rig.keyboard.dispose();
      }
    });
  }

  testWidgets('two open samples spanning the arm interval between pinches at 10 Hz', (tester) async {
    final rig = _Rig(hz: 10);
    final b = rig.builder;
    final taps = <int>[];
    await tester.pumpWidget(rig.app());
    await rig.wm.open(WindowSpec(
      id: 'pad',
      title: 'Pad',
      kind: WindowKind.widget,
      texturePx: const Size(900, 500),
      widthM: 0.55,
      anchor: const WindowAnchor(yaw: 25 * _deg, pitch: 0, distanceM: 1.2),
      content: (_) => _buttons(taps),
    ));
    rig.pose.value = const HeadPose(yaw: 12 * _deg, pitch: 0, roll: 0, timestampUs: 0);
    rig.builder.head = rig.pose.value;
    await tester.pump();
    await tester.pump();
    final target = rig.worldOf(tester, find.byKey(const ValueKey('button1')), 'pad');

    Future<void> playLive() async {
      while (rig.played < b.frames.length) {
        final frame = b.frames[rig.played++];
        rig.tracker.nowUs = () => frame.captureUs + 140000;
        rig.tracker.ingestLive(frame);
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    Future<void> samples(int count, double pinch) async {
      b.hold(target, count * 100.0, pinch: pinch);
      await playLive();
      expect(rig.hub.handPointers.value.single.windowId, 'pad');
    }

    await samples(5, 0);
    await samples(4, 1);
    expect(taps, isEmpty);
    final pointer = rig.hub.handPointers.value.single;
    for (final left in [true, false]) {
      final projected = rig.scene.projectWorld(left, v3(pointer.hitWorld!), rig.pose.value)!;
      final centre = rig.scene.projectWorld(left, target, rig.pose.value)!;
      expect((projected - centre).distance, lessThan(6));
    }
    await samples(2, 0);
    expect(taps, [1]);
    expect(rig.hub.hands.value.single.armed, isTrue);
    await samples(3, 1);
    await samples(2, 0);
    expect(taps, [1, 1]);

    // One open sample is insufficient, even after a long hold.
    await samples(6, 1);
    await samples(1, 0);
    await samples(3, 1);
    expect(taps, [1, 1, 1]);
    await samples(4, 0);
    await samples(3, 1);
    for (var i = 0; i < 4; i++) {
      b.emit([]);
    }
    await playLive();
    expect(rig.hub.handPointers.value, isEmpty);
    await samples(4, 1);
    await samples(4, 0);
    expect(taps, [1, 1, 1]);
    await samples(3, 1);
    await samples(3, 0);
    expect(taps, [1, 1, 1, 1]);
    // The last open hover is just inside the button. Closing the tips
    // shifts their midpoint below its edge before contact is confirmed.
    final rect = tester.getRect(find.byKey(const ValueKey('button1')));
    final edge = rig.worldAt('pad', rect.bottomCenter - const Offset(0, 1.8));
    b.hold(edge, 1000);
    await playLive();
    final hover = rig.hub.pointerPosition.value!;
    expect(rect.contains(hover), isTrue);
    b.hold(edge, 300, pinch: 1);
    await playLive();
    expect((rig.hub.pointerPosition.value! - hover).distance, lessThan(0.1));
    b.hold(edge, 300);
    await playLive();
    expect(taps, [1, 1, 1, 1, 1]);

    // Just outside the opposite edge, closing must not pull the press in.
    final outside = rig.worldAt('pad', rect.topCenter - const Offset(0, 1.8));
    b.hold(outside, 1000);
    await playLive();
    expect(rect.contains(rig.hub.pointerPosition.value!), isFalse);
    b.hold(outside, 300, pinch: 1);
    b.hold(outside, 300);
    await playLive();
    expect(taps, [1, 1, 1, 1, 1]);

    // Aim vertically clear of the entire row, still on this window.
    final blank = rig.registry.planes['pad']!.pointAt(0, 0.09);
    b.hold(blank, 1000);
    b.hold(blank, 300, pinch: 1);
    await playLive();
    final off = rig.hub.handPointers.value.single;
    expect(off.windowId, 'pad');
    expect(off.pressing, isTrue);
    for (var i = 0; i < 3; i++) {
      expect(tester.getRect(find.byKey(ValueKey('button$i'))).contains(off.eyePx), isFalse);
    }
    b.hold(blank, 300);
    await playLive();
    rig.dispose();
    expect(taps, [1, 1, 1, 1, 1]);
  });

  testWidgets('pinch-tap on a button of a window seen 25 degrees off axis: only that button fires', (tester) async {
    final rig = _Rig();
    final taps = <int>[];
    await tester.pumpWidget(rig.app());
    await rig.wm.open(WindowSpec(
      id: 'pad',
      title: 'Pad',
      kind: WindowKind.widget,
      texturePx: const Size(900, 500),
      widthM: 0.55,
      anchor: const WindowAnchor(yaw: 25 * _deg, pitch: 0, distanceM: 1.2),
      content: (_) => _buttons(taps),
    ));
    rig.pose.value = const HeadPose(yaw: 12 * _deg, pitch: 0, roll: 0, timestampUs: 0);
    rig.builder.head = rig.pose.value;
    await tester.pump();
    await tester.pump();
    final target = rig.worldOf(tester, find.byKey(const ValueKey('button1')), 'pad');
    rig.builder.tap(target);
    await rig.play(tester);
    expect(taps, [1]);
    // Hovering it first lit it up: the hover went to that window.
    expect(rig.hub.handPointers.value.single.windowId, 'pad');
    // And the next one along.
    rig.builder.tap(rig.worldOf(tester, find.byKey(const ValueKey('button2')), 'pad'));
    await rig.play(tester);
    expect(taps, [1, 2]);
    rig.dispose();
  });

  testWidgets('drag a window by its bar across the room while the head turns: it lands under the hand at its distance', (tester) async {
    final rig = _Rig();
    await tester.pumpWidget(rig.app());
    await rig.wm.open(WindowSpec(
      id: 'pad',
      title: 'Pad',
      kind: WindowKind.widget,
      texturePx: const Size(900, 500),
      widthM: 0.5,
      anchor: const WindowAnchor(yaw: 0, pitch: 0, distanceM: 1.3),
      content: (_) => const SizedBox(),
    ));
    await tester.pump();
    await tester.pump();
    final bar = rig.registry.of('pad').firstWhere((r) => r.kind == WindowRegionKind.bar).rect.center;
    final grab = rig.worldAt('pad', bar);
    final local = rig.registry.planes['pad']!.intersect(Vector3.zero(), grab)!;
    final b = rig.builder;
    b.hold(grab, 300);
    b.pinchTo(grab, 0, 1, 130);
    b.hold(grab, 100, pinch: 1);
    // Carry it 40 degrees right and 8 up while the head follows 30 degrees.
    final dest = directionOfAngles(40 * _deg, 8 * _deg) * grab.length;
    b.move(grab, dest, 900, pinch: 1, headTo: const HeadPose(yaw: 30 * _deg, pitch: 4 * _deg, roll: 0, timestampUs: 0));
    b.hold(dest, 100, pinch: 1);
    b.pinchTo(dest, 1, 0, 130);
    b.hold(dest, 100);
    await rig.play(tester);
    final w = rig.wm.byId('pad')!;
    final plane = WorldPlane.fromAnchor('pad', (yaw: w.anchor.yaw, pitch: w.anchor.pitch, distanceM: w.anchor.distanceM), w.widthM, w.heightM);
    final grabNow = plane.pointAt(local.lx, local.ly);
    final err = angleBetween(grabNow, dest) / _deg;
    // ignore: avoid_print
    print('window drag: grabbed point ${err.toStringAsFixed(2)} deg from the hand, distance ${w.anchor.distanceM.toStringAsFixed(3)} m, '
        'yaw ${(w.anchor.yaw / _deg).toStringAsFixed(1)} pitch ${(w.anchor.pitch / _deg).toStringAsFixed(1)}');
    expect(err, lessThan(1.5));
    expect(w.anchor.distanceM, closeTo(1.3, 0.05));
    rig.dispose();
  });

  testWidgets('pinch and drag on content scrolls it', (tester) async {
    final rig = _Rig();
    final scroll = ScrollController();
    await tester.pumpWidget(rig.app());
    await rig.wm.open(WindowSpec(
      id: 'list',
      title: 'List',
      kind: WindowKind.widget,
      texturePx: const Size(700, 900),
      widthM: 0.4,
      anchor: const WindowAnchor(yaw: -10 * _deg, pitch: 0, distanceM: 1.1),
      content: (_) => ListView.builder(
        controller: scroll,
        itemCount: 60,
        itemBuilder: (_, i) => SizedBox(height: 40, child: Text('row $i')),
      ),
    ));
    await tester.pump();
    await tester.pump();
    final start = rig.worldAt('list', rig.registry.frames['list']!.center + const Offset(0, 25));
    final up = directionOfAngles(-10 * _deg, 6 * _deg) * start.length;
    final b = rig.builder;
    b.hold(start, 300);
    b.pinchTo(start, 0, 1, 130);
    b.move(start, up, 400, pinch: 1);
    b.pinchTo(up, 1, 0, 130);
    b.hold(up, 300);
    await rig.play(tester);
    await tester.pumpAndSettle();
    // ignore: avoid_print
    print('scroll: offset ${scroll.offset.toStringAsFixed(0)} px');
    expect(scroll.offset, greaterThan(60));
    rig.dispose();
  });

  testWidgets('type a word: pinch the notes field, then pinch the keys of the floating keyboard', (tester) async {
    final rig = _Rig();
    await tester.pumpWidget(rig.app());
    await rig.wm.open(WindowSpec(
      id: 'notes',
      title: 'Notes',
      kind: WindowKind.widget,
      texturePx: const Size(900, 700),
      widthM: 0.5,
      anchor: const WindowAnchor(yaw: 0, pitch: 8 * _deg, distanceM: 1.2),
      content: (_) => const NotesPanel(),
    ));
    await tester.pump();
    await tester.pump();
    final field = rig.registry.of('notes').firstWhere((r) => r.kind == WindowRegionKind.field).rect.center;
    rig.builder.tap(rig.worldAt('notes', field));
    await rig.play(tester);
    await tester.pump();
    await tester.pump();
    expect(rig.keyboard.visible, isTrue);
    expect(rig.registry.planes['keyboard'], isNotNull);
    // The keys' rectangles in the keyboard's own px, onto its plane.
    final kbPlane = rig.registry.planes['keyboard']!;
    final kbHeight = GlassKeyboard.heightFor(5, 56, width: 760);
    final slots = GlassKeyboard.layoutSlots(englishLayout.letters, 760, 56);
    Vector3 keyWorld(String c) {
      final s = slots.firstWhere((s) => s.def.base == c);
      final x = s.rect.center.dx / 760 - 0.5, y = 0.5 - s.rect.center.dy / kbHeight;
      return kbPlane.pointAt(x * kbPlane.widthM, y * kbPlane.heightM);
    }

    for (final c in 'hello'.split('')) {
      rig.builder.tap(keyWorld(c), settleMs: 250);
    }
    await rig.play(tester);
    await tester.pump();
    // ignore: avoid_print
    print('typed: "${NotesPanel.controller.text}"');
    expect(NotesPanel.controller.text.toLowerCase(), 'hello');
    rig.dispose();
  });

  void expectVisiblePoke(_Rig rig) {
    for (final frame in rig.builder.frames) {
      for (final hand in frame.hands) {
        final seen = frame.seen;
        final margin = Rect.fromLTRB(seen.left - 0.05 * seen.width,
            seen.top - 0.05 * seen.height, seen.right + 0.05 * seen.width,
            seen.bottom + 0.05 * seen.height);
        final count = hand.image.where(seen.contains).length;
        expect(count / hand.image.length >= rig.tunables.minInFrame ||
            (margin.contains(hand.image[4]) && margin.contains(hand.image[8])),
            isTrue, reason: 'the synthetic hand must be camera-observable');
      }
    }
  }

  testWidgets('poke: out-of-frame synthetic hand cannot press a button', (tester) async {
    final rig = _Rig();
    final taps = <int>[];
    await tester.pumpWidget(rig.app());
    await rig.wm.open(WindowSpec(
      id: 'near',
      title: 'Near',
      kind: WindowKind.widget,
      texturePx: const Size(900, 500),
      widthM: 0.3,
      anchor: const WindowAnchor(yaw: 0, pitch: -12 * _deg, distanceM: 0.45),
      content: (_) => _buttons(taps),
    ));
    await tester.pump();
    await tester.pump();
    final onButton = rig.worldOf(tester, find.byKey(const ValueKey('button0')), 'near');
    final plane = rig.registry.planes['near']!;
    final front = onButton - plane.normal * 0.08;
    final through = onButton + plane.normal * 0.01;
    final b = rig.builder;
    b.pokeMove(front, front, 200);
    b.pokeMove(front, through, 300);
    b.pokeMove(through, front, 300);
    await rig.play(tester);
    expect(taps, isEmpty);
    rig.dispose();
  });

  testWidgets('poke: a fingertip pushed into a window within reach presses the button under it', (tester) async {
    final rig = _Rig();
    final taps = <int>[];
    await tester.pumpWidget(rig.app());
    await rig.wm.open(WindowSpec(
      id: 'near',
      title: 'Near',
      kind: WindowKind.widget,
      texturePx: const Size(900, 500),
      widthM: 0.3,
      // Keep the synthetic open hand within the camera field of view.
      anchor: const WindowAnchor(yaw: 0, pitch: 15 * _deg, distanceM: 0.45),
      content: (_) => _buttons(taps),
    ));
    await tester.pump();
    await tester.pump();
    final onButton = rig.worldOf(tester, find.byKey(const ValueKey('button0')), 'near');
    final plane = rig.registry.planes['near']!;
    final front = onButton - plane.normal * 0.08;
    final through = onButton + plane.normal * 0.01;
    final b = rig.builder;
    b.pokeMove(front, front, 200);
    b.pokeMove(front, through, 300);
    b.pokeMove(through, front, 300);
    expectVisiblePoke(rig);
    await rig.play(tester);
    expect(taps, [0]);
    rig.dispose();
  });

  testWidgets('a pinch on a web page reaches it as a touch at the right point of the page', (tester) async {
    final rig = _Rig();
    await tester.pumpWidget(rig.app());
    await rig.wm.open(const WindowSpec(
      id: 'web',
      title: 'Web',
      kind: WindowKind.web,
      url: 'https://example.com',
      widthM: 0.5,
      anchor: WindowAnchor(yaw: -20 * _deg, pitch: 0, distanceM: 1.2),
    ));
    await tester.pump();
    await tester.pump();
    final plane = rig.registry.planes['web']!;
    // 30 percent across, 40 percent down the page.
    final target = plane.pointAt((0.3 - 0.5) * plane.widthM, (0.5 - 0.4) * plane.heightM);
    rig.builder.tap(target);
    await rig.play(tester);
    final touches = webCalls.where((c) => c.method == 'touch').toList();
    expect(touches.map((c) => (c.arguments as Map)['action']), containsAllInOrder(['down', 'up']));
    final down = touches.firstWhere((c) => (c.arguments as Map)['action'] == 'down').arguments as Map;
    // ignore: avoid_print
    print('web touch at ${down['x']}, ${down['y']} for 0.3, 0.4');
    expect((down['x'] as num).toDouble(), closeTo(0.3, 0.02));
    expect((down['y'] as num).toDouble(), closeTo(0.4, 0.02));
    rig.dispose();
  });

  testWidgets('two hands pinching a window scale it', (tester) async {
    final rig = _Rig();
    await tester.pumpWidget(rig.app());
    await rig.wm.open(WindowSpec(
      id: 'pad',
      title: 'Pad',
      kind: WindowKind.widget,
      texturePx: const Size(900, 500),
      widthM: 0.5,
      anchor: const WindowAnchor(yaw: 0, pitch: 0, distanceM: 1.2),
      content: (_) => const SizedBox(),
    ));
    await tester.pump();
    await tester.pump();
    final plane = rig.registry.planes['pad']!;
    final l0 = plane.pointAt(-0.1, 0), r0 = plane.pointAt(0.1, 0);
    final l1 = plane.pointAt(-0.2, 0), r1 = plane.pointAt(0.2, 0);
    final b = rig.builder;
    RawHand at(Vector3 t, double pinch, {bool left = false}) => b.hand(pinchHead: b.aimPoint(t, 0.42, b.head), pinch: pinch, left: left);
    for (var i = 0; i < 12; i++) {
      b.emit([at(r0, 0), at(l0, 0, left: true)]);
    }
    for (var i = 1; i <= 4; i++) {
      b.emit([at(r0, i / 4), at(l0, 0, left: true)]);
    }
    for (var i = 1; i <= 4; i++) {
      b.emit([at(r0, 1), at(l0, i / 4, left: true)]);
    }
    for (var i = 1; i <= 15; i++) {
      final f = i / 15;
      b.emit([at(r0 + (r1 - r0) * f, 1), at(l0 + (l1 - l0) * f, 1, left: true)]);
    }
    for (var i = 1; i <= 4; i++) {
      b.emit([at(r1, 1 - i / 4), at(l1, 1 - i / 4, left: true)]);
    }
    await rig.play(tester);
    final w = rig.wm.byId('pad')!;
    // ignore: avoid_print
    print('two-hand scale: width ${w.widthM.toStringAsFixed(3)} m from 0.5');
    expect(w.widthM, closeTo(1.0, 0.12));
    rig.dispose();
  });

  testWidgets('a key tapped while the head drifts 2 degrees during the pinch still types that key', (tester) async {
    final rig = _Rig();
    await tester.pumpWidget(rig.app());
    await rig.wm.open(WindowSpec(
      id: 'notes',
      title: 'Notes',
      kind: WindowKind.widget,
      texturePx: const Size(900, 700),
      widthM: 0.5,
      anchor: const WindowAnchor(yaw: 0, pitch: 8 * _deg, distanceM: 1.2),
      content: (_) => const NotesPanel(),
    ));
    await tester.pump();
    await tester.pump();
    final field = rig.registry.of('notes').firstWhere((r) => r.kind == WindowRegionKind.field).rect.center;
    rig.builder.tap(rig.worldAt('notes', field));
    await rig.play(tester);
    await tester.pump();
    final kbPlane = rig.registry.planes['keyboard']!;
    final kbHeight = GlassKeyboard.heightFor(5, 56, width: 760);
    final slot = GlassKeyboard.layoutSlots(englishLayout.letters, 760, 56).firstWhere((s) => s.def.base == 'k');
    final key = kbPlane.pointAt((slot.rect.center.dx / 760 - 0.5) * kbPlane.widthM, (0.5 - slot.rect.center.dy / kbHeight) * kbPlane.heightM);
    final b = rig.builder;
    b.hold(key, 300);
    // The head turns 2 degrees right over the pinch; the hand stays on the key.
    final h0 = b.head;
    for (var i = 1; i <= 14; i++) {
      b.head = HeadPose(yaw: h0.yaw + 2 * _deg * i / 14, pitch: h0.pitch, roll: 0, timestampUs: 0);
      final pinch = i <= 4 ? i / 4 : (i <= 10 ? 1.0 : (14 - i) / 4);
      b.emit([b.hand(pinchHead: b.aimPoint(key, 0.42, b.head), pinch: pinch)]);
    }
    b.hold(key, 150);
    await rig.play(tester);
    await tester.pump();
    expect(NotesPanel.controller.text.toLowerCase(), 'k');
    rig.dispose();
  });

  testWidgets('grab depth like visionOS: the hand 10 cm nearer brings the window about 32 cm nearer, 10 cm farther sends it back and on', (tester) async {
    final rig = _Rig();
    await tester.pumpWidget(rig.app());
    await rig.wm.open(WindowSpec(
      id: 'pad',
      title: 'Pad',
      kind: WindowKind.widget,
      texturePx: const Size(900, 500),
      widthM: 0.5,
      anchor: const WindowAnchor(yaw: 0, pitch: 0, distanceM: 1.6),
      content: (_) => const SizedBox(),
    ));
    await tester.pump();
    await tester.pump();
    final bar = rig.registry.of('pad').firstWhere((r) => r.kind == WindowRegionKind.bar).rect.center;
    final grab = rig.worldAt('pad', bar);
    final b = rig.builder;
    b.hold(grab, 300, depth: 0.45);
    b.pinchTo(grab, 0, 1, 130, depth: 0.45);
    // The hand 10 cm toward the body, held: the window comes nearer.
    b.move(grab, grab, 500, pinch: 1, depth: 0.45, depthTo: 0.35);
    b.hold(grab, 500, pinch: 1, depth: 0.35);
    await rig.play(tester);
    final near = rig.wm.byId('pad')!.anchor.distanceM;
    // Then 20 cm away from the body: past where it started.
    b.move(grab, grab, 700, pinch: 1, depth: 0.35, depthTo: 0.55);
    b.hold(grab, 500, pinch: 1, depth: 0.55);
    b.pinchTo(grab, 1, 0, 130, depth: 0.55);
    b.hold(grab, 100, depth: 0.55);
    await rig.play(tester);
    final far = rig.wm.byId('pad')!;
    // ignore: avoid_print
    print('grab depth: 1.60 m, hand -10 cm -> ${near.toStringAsFixed(2)} m, hand +10 cm from the start -> ${far.anchor.distanceM.toStringAsFixed(2)} m, width ${far.widthM} m');
    // Gain 4 past a 2 cm dead band: 4 x 8 cm = 32 cm.
    expect(near, closeTo(1.6 - 0.32, 0.08));
    expect(far.anchor.distanceM, closeTo(1.6 + 0.32, 0.08));
    expect(far.widthM, 0.5, reason: 'the size in metres stays; only the distance changes');
    rig.dispose();
  });

  testWidgets('a sideways drag with the head still keeps the window at its distance (push and pull uses reach)', (tester) async {
    final rig = _Rig();
    await tester.pumpWidget(rig.app());
    await rig.wm.open(WindowSpec(
      id: 'pad',
      title: 'Pad',
      kind: WindowKind.widget,
      texturePx: const Size(900, 500),
      widthM: 0.5,
      anchor: const WindowAnchor(yaw: -15 * _deg, pitch: 0, distanceM: 1.3),
      content: (_) => const SizedBox(),
    ));
    await tester.pump();
    await tester.pump();
    final bar = rig.registry.of('pad').firstWhere((r) => r.kind == WindowRegionKind.bar).rect.center;
    final grab = rig.worldAt('pad', bar);
    final dest = directionOfAngles(20 * _deg, -2 * _deg) * grab.length;
    final b = rig.builder;
    b.hold(grab, 300);
    b.pinchTo(grab, 0, 1, 130);
    b.move(grab, dest, 900, pinch: 1);
    b.pinchTo(dest, 1, 0, 130);
    b.hold(dest, 100);
    await rig.play(tester);
    final w = rig.wm.byId('pad')!;
    // ignore: avoid_print
    print('sideways drag: distance ${w.anchor.distanceM.toStringAsFixed(3)} m, yaw ${(w.anchor.yaw / _deg).toStringAsFixed(1)} deg');
    expect(w.anchor.distanceM, closeTo(1.3, 0.05));
    expect(w.anchor.yaw / _deg, greaterThan(15));
    rig.dispose();
  });

  testWidgets('a fingertip already at a near window does not press it; one that comes in from the front does', (tester) async {
    final rig = _Rig();
    final taps = <int>[];
    await tester.pumpWidget(rig.app());
    await rig.wm.open(WindowSpec(
      id: 'near',
      title: 'Near',
      kind: WindowKind.widget,
      texturePx: const Size(900, 500),
      widthM: 0.3,
      // Keep the synthetic open hand within the camera field of view.
      anchor: const WindowAnchor(yaw: 0, pitch: 15 * _deg, distanceM: 0.45),
      content: (_) => _buttons(taps),
    ));
    await tester.pump();
    await tester.pump();
    final onButton = rig.worldOf(tester, find.byKey(const ValueKey('button2')), 'near');
    final plane = rig.registry.planes['near']!;
    final at = onButton + plane.normal * 0.003;
    rig.builder.pokeMove(at, at, 600);
    expectVisiblePoke(rig);
    await rig.play(tester);
    expect(taps, isEmpty, reason: 'a hand that appears at the surface does not press');
    final front = onButton - plane.normal * 0.07;
    rig.builder.pokeMove(at, front, 250);
    rig.builder.pokeMove(front, at + plane.normal * 0.01, 300);
    rig.builder.pokeMove(at, front, 250);
    expectVisiblePoke(rig);
    await rig.play(tester);
    expect(taps, [2]);
    rig.dispose();
  });

  testWidgets('head-locked controls: a pinch on the toolbar home button and on the top bar Orion mark fires them, over a window behind', (tester) async {
    final rig = _Rig();
    var home = 0, orion = 0, more = 0;
    rig.overlay = () => HeadLockedBars(
          isLeft: true,
          eyeSize: _eye,
          registry: rig.registry,
          orionState: OrionState.idle,
          onHome: () => home++,
          onOrionTap: () => orion++,
          onMore: () => more++,
          toolbarBottom: HeadLockedBars.toolbarBottomFor(_eye, rig.scene.cameraRect(true)),
          // The headset's angular layout, as the shell draws it.
          scene: rig.scene,
        );
    await tester.pumpWidget(rig.app());
    // A large window right behind the toolbar and the top bar.
    await rig.wm.open(WindowSpec(
      id: 'wall',
      title: 'Wall',
      kind: WindowKind.widget,
      texturePx: const Size(1400, 1100),
      widthM: 1.6,
      anchor: const WindowAnchor(yaw: 0, pitch: 0, distanceM: 1.25),
      content: (_) => const ColoredBox(color: Color(0xFF223344)),
    ));
    await tester.pump();
    await tester.pump();
    expect(rig.registry.headLocked.keys, containsAll([HeadLockedBars.topBar, HeadLockedBars.toolbar]));
    // The whole toolbar is inside the camera image, with a margin.
    final toolbar = rig.registry.headLocked[HeadLockedBars.toolbar]!()!;
    final camBottom = rig.scene.toCameraPoint(true, toolbar.bottomCenter).dy;
    // ignore: avoid_print
    print('toolbar: bottom offset ${HeadLockedBars.toolbarBottomFor(_eye, rig.scene.cameraRect(true)).toStringAsFixed(0)} px, lower edge at ${(camBottom * 100).toStringAsFixed(0)}% of the camera image');
    expect(camBottom, lessThanOrEqualTo(0.87));
    // The world point at the head-locked distance behind a left eye px.
    Vector3 headLockedAt(Offset px) {
      final (o, d) = RayCaster.eyeRay(rig.scene, px, rig.registry.drawnPose);
      return o + d * 1.2;
    }

    final homePx = tester.getCenter(find.byKey(const ValueKey('toolbar-home')));
    rig.builder.tap(headLockedAt(homePx));
    await rig.play(tester);
    await tester.pump(const Duration(milliseconds: 300));
    expect(home, 1);
    final morePx = tester.getCenter(find.byKey(const ValueKey('toolbar-more')));
    rig.builder.tap(headLockedAt(morePx));
    await rig.play(tester);
    await tester.pump(const Duration(milliseconds: 300));
    expect(more, 1);
    final markPx = tester.getCenter(find.descendant(of: find.byType(ControlBar), matching: find.byType(HoverTarget)).last);
    rig.builder.tap(headLockedAt(markPx));
    await rig.play(tester);
    await tester.pump(const Duration(milliseconds: 300));
    expect(orion, 1);
    expect(home, 1);
    // ignore: avoid_print
    print('head-locked: home $home, more $more, orion $orion (home at $homePx, mark at $markPx)');
    rig.dispose();
  });
}
