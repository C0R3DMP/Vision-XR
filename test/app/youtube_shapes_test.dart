import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orion_vision/core/apps.dart';
import 'package:orion_vision/core/input.dart';
import 'package:orion_vision/core/viewer.dart';
import 'package:orion_vision/shell/app_specs.dart';
import 'package:orion_vision/shell/comfort.dart';
import 'package:orion_vision/shell/render_quality.dart';
import 'package:orion_vision/shell/scene.dart';
import 'package:orion_vision/windows/web_window_options.dart';
import 'package:orion_vision/windows/window_manager_impl.dart';

/// Exercises both playback shapes through the ordinary window manager.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final creates = <Map<Object?, Object?>>[];
  final navigations = <String>[];
  final jpeg = Uint8List.fromList(<int>[0xFF, 0xD8, 0xFF, 0xE0, 0, 16, 0x4A, 0x46, 0x49, 0x46, 0, 0xFF, 0xD9]);
  const s22 = ScreenGeometry(sizeLogical: Size(3088 / 3.5, 1440 / 3.5), pixelRatio: 3.5, xdpi: 500);
  final scene = SceneGeometry(
    eyeSize: Size(s22.sizeLogical.width / 2, s22.sizeLogical.height),
    viewer: ViewerProfile.g05,
    screen: s22,
    stereo: true,
    cameraAspect: 16 / 9,
    cameraHfovDeg: 72.3,
    fillPassthrough: true,
  );

  setUp(() {
    creates.clear();
    navigations.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('orion/web'),
      (call) async {
        if (call.method == 'create') {
          creates.add(call.arguments as Map<Object?, Object?>);
          return {'textureId': creates.length};
        }
        if (call.method == 'navigate') navigations.add((call.arguments as Map)['url'] as String);
        if (call.method == 'screenshot') return jpeg;
        return null;
      },
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockStreamHandler(
      const EventChannel('orion/web/events'),
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
  });

  WindowManagerImpl manager() {
    final wm = WindowManagerImpl(input: InputHub(), currentGaze: () => (0, 0))..start();
    installWebQuality(wm, ComfortSettings(null), () => scene, () => 3.5);
    return wm;
  }

  void expectBigScreen(WindowManagerImpl wm, Map<Object?, Object?> create, {String? query}) {
    final w = wm.byId(kYouTubeWideId)!;
    expect(w.widthM, kWideVideoWidthM);
    expect(w.anchor.distanceM, kWideVideoDistanceM);
    expect(w.spec.aspect, closeTo(9 / 16, 1e-9), reason: '16:9');
    expect(w.spec.nominalSize, const Size(960, 540), reason: 'the desktop page at 960 x 540 CSS px');
    expect(RenderQuality.windowDeg(widthM: w.widthM, distanceM: w.anchor.distanceM), closeTo(40.2, 0.3));
    expect(create['url'], youtubeUrl(query: query));
    expect(create['userAgent'], WebWindowOptions.desktop);
    expect(create['pageScript'], youtubeFillScript);
    expect(create['dark'], isTrue, reason: 'the comfort default');
    final width = (create['width'] as num).toDouble();
    expect(width * 160 / (create['dpi'] as num), closeTo(960, 6), reason: 'the texture keeps the CSS layout');
    expect(width, lessThan(kWideVideoTexture.width), reason: 'rendered at its size on screen, not at 1920');
    // ignore: avoid_print
    print('BIGSCREEN texture ${create['width']} x ${create['height']} at ${create['dpi']} dpi for ${w.widthM} m at ${w.anchor.distanceM} m');
  }

  test('ordinary YouTube opens the big screen', () async {
    final wm = manager();
    await wm.open(specForApp(AppCatalog.youtube));
    expectBigScreen(wm, creates.single);
    wm.dispose();
  });

  test('ordinary Shorts opens the vertical feed independently', () async {
    final wm = manager();
    await wm.open(specForApp(AppCatalog.youtube, layout: WindowLayout.verticalShorts));
    final win = wm.byId(kYouTubeShortsId)!;
    expect(win.spec.url, 'https://m.youtube.com/shorts');
    expect(win.spec.aspect, greaterThan(1));
    expect(wm.byId(kYouTubeWideId), isNull);
    wm.dispose();
  });

  test('ordinary YouTube window is reused for a second search', () async {
    final wm = manager();
    await wm.open(specForApp(AppCatalog.youtube, query: 'lofi'));
    expectBigScreen(wm, creates.single, query: 'lofi');
    await wm.navigate(kYouTubeWideId, youtubeUrl(query: 'jazz for work'));
    expect(creates, hasLength(1));
    expect(navigations, [youtubeUrl(query: 'jazz for work')]);
    wm.dispose();
  });

  test('the Home View tile and a layout-less open are the big screen; Shorts never by default', () {
    expect(specForApp(AppCatalog.youtube).id, kYouTubeWideId);
    expect(WebWindowOptions.of(specForApp(AppCatalog.youtube))!.bigScreen, isTrue);
    expect(specForApp(AppCatalog.youtube, native: true).kind.name, 'web', reason: 'the big screen is the web player');
    expect(specForApp(AppCatalog.youtube, layout: WindowLayout.verticalShorts).id, kYouTubeShortsId);
    expect(specForApp(AppCatalog.instagram).id, 'instagram');
    expect(WebWindowOptions.of(specForApp(AppCatalog.instagram)), isNull);
  });


}
