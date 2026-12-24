
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/core/input.dart';
import 'package:orion_vision/core/viewer.dart';
import 'package:orion_vision/core/window_manager.dart';
import 'package:orion_vision/shell/eye_view.dart';
import 'package:orion_vision/shell/interaction.dart';
import 'package:orion_vision/shell/pointer_synth.dart';
import 'package:orion_vision/shell/scene.dart';
import 'package:orion_vision/windows/window_manager_impl.dart';

/// A hand whose pinch pointer sits at [eyePx] in the left eye.
HandState handAt(SceneGeometry scene, Offset eyePx, {required bool pinching}) {
  final n = scene.toCameraPoint(true, eyePx);
  final pts = List<Offset>.filled(21, n);
  return HandState(hand: Handedness.right, landmarks: pts, pinch: pinching ? 1 : 0, pinching: pinching, timestampMs: 0);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final webCalls = <MethodCall>[];

  setUp(() {
    webCalls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('orion/web'),
      (call) async {
        webCalls.add(call);
        if (call.method == 'create') return {'textureId': 7};
        return null;
      },
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockStreamHandler(
      const EventChannel('orion/web/events'),
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
  });

  testWidgets('a pinch moves a window by its bar, taps its content and closes it', (tester) async {
    const eye = Size(441, 411);
    final hub = InputHub();
    final registry = RegionRegistry();
    final wm = WindowManagerImpl(input: hub, currentGaze: () => (0, 0))..start();
    final scene = SceneGeometry(
      eyeSize: eye,
      viewer: ViewerProfile.g10,
      screen: ScreenGeometry.s22Ultra,
      stereo: true,
      cameraAspect: 16 / 9,
      cameraHfovDeg: 75,
      fillPassthrough: true,
    );
    final interaction = WindowInteraction(windows: wm, hub: hub, scene: () => scene);
    final synth = PointerSynth(hub: hub, windows: wm, registry: registry, scene: () => scene)..start();

    await tester.pumpWidget(
      MaterialApp(
        home: OrionScope(
          windows: wm,
          input: hub,
          child: Stack(
            children: [
              Positioned(
                left: 0,
                top: 0,
                child: AnimatedBuilder(
                  animation: wm,
                  builder: (context, _) => EyeView(
                    isLeft: true,
                    scene: scene,
                    windows: wm,
                    hub: hub,
                    registry: registry,
                    interaction: interaction,
                    pose: HeadPose.zero,
                    cameraTextureId: null,
                    showSkeleton: false,
                    hud: null,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );

    await wm.open(const WindowSpec(id: 'instagram', title: 'Instagram', kind: WindowKind.web, url: 'https://x', widthM: 0.5));
    await tester.pump();
    await tester.pump();
    expect(webCalls.map((c) => c.method), contains('create'));
    final frame = registry.frames['instagram']!;
    expect(frame.width, greaterThan(50));
    RegionRect region(WindowRegionKind k) => registry.of('instagram').firstWhere((r) => r.kind == k);
    final bar = region(WindowRegionKind.bar).rect;
    final close = region(WindowRegionKind.close).rect;
    expect(bar.top, greaterThan(frame.bottom - 1), reason: 'the bar sits below the content');

    // Hover, then pinch on the bar and drag right.
    final yaw0 = wm.byId('instagram')!.anchor.yaw;
    hub.hands.value = [handAt(scene, bar.center, pinching: false)];
    await tester.pump();
    hub.hands.value = [handAt(scene, bar.center, pinching: true)];
    await tester.pump();
    expect(hub.hover.value?.region, WindowRegionKind.bar);
    expect(interaction.holding, isTrue);
    hub.hands.value = [handAt(scene, bar.center + const Offset(30, 0), pinching: true)];
    await tester.pump();
    hub.hands.value = [handAt(scene, bar.center + const Offset(30, 0), pinching: false)];
    await tester.pump();
    expect(wm.byId('instagram')!.anchor.yaw, greaterThan(yaw0), reason: 'the drag turned the window right');

    // A pinch on the content is a touch on the page.
    await tester.pump();
    final content = registry.frames['instagram']!.center;
    hub.hands.value = [handAt(scene, content, pinching: true)];
    await tester.pump();
    hub.hands.value = [handAt(scene, content, pinching: false)];
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    final touches = webCalls.where((c) => c.method == 'touch').map((c) => (c.arguments as Map)['action']).toList();
    expect(touches, containsAllInOrder(['down', 'up']));

    // A pinch on the close circle closes it.
    await tester.pump();
    final closeNow = registry.of('instagram').firstWhere((r) => r.kind == WindowRegionKind.close).rect.center;
    hub.hands.value = [handAt(scene, closeNow, pinching: true)];
    await tester.pump();
    hub.hands.value = [handAt(scene, closeNow, pinching: false)];
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    expect(wm.byId('instagram'), isNull);
    expect(webCalls.map((c) => c.method), contains('destroy'));
    expect(close.width, greaterThan(0));

    synth.stop();
    hub.hands.value = const [];
    await tester.pump();
  });
}
